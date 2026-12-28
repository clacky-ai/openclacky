# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module Clacky
  module CodeReview
    # GitHub client for the code review panel: GraphQL for searches and pull
    # request detail, REST for commits, per-file patches (GraphQL does not
    # expose diff patches), approvals and comments.
    class GitHub
      API_ROOT = "https://api.github.com"
      GRAPHQL_ENDPOINT = "#{API_ROOT}/graphql".freeze
      USER_AGENT = "openclacky-code-review"
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 20
      MAX_RESPONSE_BYTES = 8 * 1024 * 1024
      FILES_PER_PAGE = 100
      FILES_MAX_PAGES = 5
      INSTALLATIONS_PER_PAGE = 100

      class Error < StandardError
        attr_reader :status, :error_type

        def initialize(message, status: nil, error_type: nil)
          super(message)
          @status = status
          @error_type = error_type
        end
      end

      Response = Struct.new(:status, :headers, :body)

      # Search qualifiers behind the panel's "板块" filter. Every query is
      # cross-repo on purpose — the panel mirrors github.com/pulls, not the
      # repository a session happens to be in.
      SEARCH_QUERIES = {
        "recent" => "is:pr is:open involves:@me sort:updated-desc",
        "created" => "is:pr is:open author:@me sort:updated-desc",
        "review_requested" => "is:pr is:open review-requested:@me sort:updated-desc",
        "merged" => "is:pr is:merged involves:@me sort:updated-desc"
      }.freeze

      # GitHub's review-requested qualifier ignores pull requests that were
      # only assigned to the viewer, so "待我审查" merges those in.
      EXTRA_QUERIES = {
        "review_requested" => ["is:pr is:open assignee:@me sort:updated-desc"].freeze
      }.freeze

      SEARCH_QUERY = <<~GRAPHQL
        query($q: String!, $first: Int!) {
          search(query: $q, type: ISSUE, first: $first) {
            nodes {
              ... on PullRequest {
                number
                title
                url
                isDraft
                state
                merged
                additions
                deletions
                changedFiles
                createdAt
                updatedAt
                headRefName
                baseRefName
                reviewDecision
                repository { nameWithOwner }
                author { login avatarUrl }
                comments { totalCount }
                commits(last: 1) {
                  nodes {
                    commit {
                      statusCheckRollup { state }
                    }
                  }
                }
              }
            }
          }
        }
      GRAPHQL

      DETAIL_QUERY = <<~GRAPHQL
        query($owner: String!, $name: String!, $number: Int!) {
          repository(owner: $owner, name: $name) {
            mergeCommitAllowed
            squashMergeAllowed
            rebaseMergeAllowed
            pullRequest(number: $number) {
              number
              title
              url
              state
              isDraft
              merged
              mergedAt
              createdAt
              updatedAt
              body
              additions
              deletions
              changedFiles
              headRefName
              baseRefName
              reviewDecision
              mergeable
              mergeStateStatus
              repository { nameWithOwner }
              author { login avatarUrl }
              reviewRequests(first: 30) {
                nodes {
                  requestedReviewer {
                    __typename
                    ... on User { login avatarUrl }
                    ... on Bot { login avatarUrl }
                    ... on Team { name slug }
                  }
                }
              }
              reviews(first: 50) {
                nodes {
                  author { login avatarUrl }
                  state
                  body
                  submittedAt
                }
              }
              comments(first: 100) {
                totalCount
                nodes {
                  author { login avatarUrl }
                  body
                  createdAt
                }
              }
              commits(last: 1) {
                nodes {
                  commit {
                    statusCheckRollup {
                      state
                      contexts(first: 50) {
                        nodes {
                          __typename
                          ... on CheckRun { name conclusion status detailsUrl }
                          ... on StatusContext { context state targetUrl }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      GRAPHQL

      VIEWER_QUERY = <<~GRAPHQL
        query {
          viewer {
            login
            name
            avatarUrl
          }
        }
      GRAPHQL

      TEAMS_QUERY = <<~GRAPHQL
        query($login: String!) {
          viewer {
            organizations(first: 30) {
              nodes {
                login
                teams(first: 100, userLogins: [$login]) {
                  nodes { slug }
                }
              }
            }
          }
        }
      GRAPHQL

      def initialize(token:, requester: nil)
        @token = token.to_s
        @requester = requester || method(:default_request)
      end

      def viewer
        data = graphql(VIEWER_QUERY, {})
        node = data["viewer"] || {}
        {
          "login" => node["login"].to_s,
          "name" => node["name"].to_s,
          "avatar_url" => node["avatarUrl"].to_s
        }
      end

      # Teams the viewer belongs to, as "org/slug" strings. Needed because
      # `team-review-requested` only accepts an explicit team, not @me.
      def teams
        login = viewer["login"]
        return [] if login.empty?

        data = graphql(TEAMS_QUERY, "login" => login)
        orgs = data.dig("viewer", "organizations", "nodes") || []
        orgs.flat_map do |org|
          org_login = org["login"].to_s
          teams = org.dig("teams", "nodes") || []
          teams.map { |team| "#{org_login}/#{team['slug']}" }
        end.reject(&:empty?)
      end

      # `section` is one of SEARCH_QUERIES plus "team_review_requested", whose
      # query is assembled from the viewer's teams.
      def search_pull_requests(section, limit: 30)
        query = search_query_for(section)
        return [] if query.nil?

        items = search_nodes(query, limit)
        (EXTRA_QUERIES[section.to_s] || []).each do |extra|
          items = merge_items(items, search_nodes(extra, limit), limit)
        end
        items
      end

      def pull_request_detail(owner, repo, number)
        data = graphql(DETAIL_QUERY, "owner" => owner, "name" => repo, "number" => number.to_i)
        repository = data["repository"] || {}
        pr = repository["pullRequest"]
        raise Error.new("Pull request not found", status: 404, error_type: "not_found") if pr.nil?

        item = normalize_item(pr)
        item.merge(
          "body" => pr["body"].to_s,
          "merged_at" => pr["mergedAt"],
          "mergeable" => pr["mergeable"].to_s.downcase,
          "merge_state" => pr["mergeStateStatus"].to_s.downcase,
          "merge_methods" => normalize_merge_methods(repository),
          "review_requests" => normalize_review_requests(pr),
          "reviews" => normalize_reviews(pr),
          "comments" => normalize_comments(pr),
          "checks" => normalize_checks(pr)
        )
      end

      def pull_commits(owner, repo, number)
        list = rest_get("/repos/#{owner}/#{repo}/pulls/#{number.to_i}/commits?per_page=50")
        Array(list).map do |entry|
          commit = entry["commit"].is_a?(Hash) ? entry["commit"] : {}
          author = commit["author"].is_a?(Hash) ? commit["author"] : {}
          gh_author = entry["author"].is_a?(Hash) ? entry["author"] : {}
          {
            "sha" => entry["sha"].to_s[0, 7],
            "message" => commit["message"].to_s.lines.first.to_s.strip,
            "at" => author["date"].to_s,
            "author" => {
              "login" => gh_author["login"].to_s.empty? ? author["name"].to_s : gh_author["login"].to_s,
              "avatar_url" => gh_author["avatar_url"].to_s
            }
          }
        end
      end

      def pull_files(owner, repo, number)
        files = []
        page = 1
        loop do
          batch = rest_get("/repos/#{owner}/#{repo}/pulls/#{number.to_i}/files" \
                           "?per_page=#{FILES_PER_PAGE}&page=#{page}")
          break unless batch.is_a?(Array) && !batch.empty?

          batch.each do |file|
            patch = file["patch"]
            files << {
              "filename" => file["filename"].to_s,
              "previous_filename" => file["previous_filename"].to_s,
              "status" => file["status"].to_s,
              "additions" => file["additions"].to_i,
              "deletions" => file["deletions"].to_i,
              "changes" => file["changes"].to_i,
              "patch" => patch.to_s,
              "binary" => patch.nil?
            }
          end
          break if batch.size < FILES_PER_PAGE || page >= FILES_MAX_PAGES
          page += 1
        end
        files
      end

      # True when the App is installed on the account owning the repository and
      # that installation covers the repository. Writes need an installation;
      # calling the write API without one only yields a 403.
      def app_installed?(owner, repo)
        data = rest_get("/user/installations?per_page=#{INSTALLATIONS_PER_PAGE}")
        list = data.is_a?(Hash) ? Array(data["installations"]) : []
        target = "#{owner}/#{repo}".downcase
        list.any? do |installation|
          next false unless installation.is_a?(Hash)
          account = installation["account"].is_a?(Hash) ? installation["account"] : {}
          next false unless account["login"].to_s.downcase == owner.to_s.downcase
          next true if installation["repository_selection"].to_s == "all"
          installation_covers_repo?(installation["id"], target)
        end
      end

      def approve_pull_request(owner, repo, number)
        rest_post("/repos/#{owner}/#{repo}/pulls/#{number.to_i}/reviews", "event" => "APPROVE")
      end

      def merge_pull_request(owner, repo, number, method = nil)
        payload = method.to_s.empty? ? {} : { "merge_method" => method.to_s }
        rest_put("/repos/#{owner}/#{repo}/pulls/#{number.to_i}/merge", payload)
      end

      def comment_pull_request(owner, repo, number, body)
        rest_post("/repos/#{owner}/#{repo}/issues/#{number.to_i}/comments", "body" => body.to_s)
      end

      private def installation_covers_repo?(installation_id, target)
        page = 1
        loop do
          data = rest_get("/user/installations/#{installation_id}/repositories" \
                           "?per_page=#{INSTALLATIONS_PER_PAGE}&page=#{page}")
          break unless data.is_a?(Hash)
          repos = Array(data["repositories"])
          return true if repos.any? { |entry| entry.is_a?(Hash) && entry["full_name"].to_s.downcase == target }

          total = data["total_count"].to_i
          break if repos.empty? || page * INSTALLATIONS_PER_PAGE >= total
          page += 1
        end
        false
      end

      private def search_nodes(query, limit)
        data = graphql(SEARCH_QUERY, "q" => query, "first" => limit.to_i)
        nodes = data.dig("search", "nodes") || []
        nodes.map { |node| normalize_item(node) }.compact
      end

      private def merge_items(primary, extra, limit)
        merged = {}
        (primary + extra).each { |item| merged[item["id"]] ||= item }
        merged.values.sort_by { |item| item["updated_at"].to_s }.reverse.first(limit.to_i)
      end

      private def search_query_for(section)
        key = section.to_s
        return SEARCH_QUERIES[key] if SEARCH_QUERIES.key?(key)

        if key == "team_review_requested"
          teams = self.teams
          return nil if teams.empty?
          qualifiers = teams.map { |team| "team-review-requested:#{team}" }.join(" ")
          return "is:pr is:open #{qualifiers} sort:updated-desc"
        end

        nil
      end

      # --- GraphQL plumbing -------------------------------------------------

      private def graphql(query, variables)
        payload = JSON.generate("query" => query, "variables" => variables)
        response = @requester.call(
          "POST", GRAPHQL_ENDPOINT, api_headers.merge("Content-Type" => "application/json"), payload
        )
        raise_for_response(response)
        body = parse_json(response.body)
        data = body["data"].is_a?(Hash) ? body["data"] : {}
        errors = Array(body["errors"]).reject do |err|
          !data.empty? && err.is_a?(Hash) && checks_denied?(err)
        end
        unless errors.empty?
          message = errors.map { |err| err.is_a?(Hash) ? err["message"].to_s : err.to_s }
                      .reject(&:empty?).join("; ")
          message = "GitHub GraphQL error" if message.empty?
          error_type = message.include?("not accessible by integration") ? "app_not_installed" : "graphql"
          raise Error.new(message, status: response.status, error_type: error_type)
        end
        data
      end

      # Reading commits on private repositories needs the App to hold
      # `Contents: read`. Without it GitHub answers FORBIDDEN for the checks
      # block while the rest of the payload is intact, so drop those field
      # errors and let the PR render without check status.
      private def checks_denied?(error)
        return false unless error["type"].to_s == "FORBIDDEN"
        path = Array(error["path"]).map(&:to_s)
        !(path & %w[commits statusCheckRollup]).empty?
      end

      private def rest_get(path)
        response = @requester.call("GET", "#{API_ROOT}#{path}", api_headers, nil)
        raise_for_response(response)
        parse_json(response.body)
      end

      private def rest_post(path, payload)
        response = @requester.call(
          "POST", "#{API_ROOT}#{path}", api_headers.merge("Content-Type" => "application/json"), JSON.generate(payload)
        )
        raise_for_response(response)
        parse_json(response.body)
      end

      private def rest_put(path, payload)
        response = @requester.call(
          "PUT", "#{API_ROOT}#{path}", api_headers.merge("Content-Type" => "application/json"), JSON.generate(payload)
        )
        raise_for_response(response)
        parse_json(response.body)
      end

      private def api_headers
        {
          "Authorization" => "Bearer #{@token}",
          "Accept" => "application/vnd.github+json",
          "X-GitHub-Api-Version" => "2022-11-28",
          "User-Agent" => USER_AGENT
        }
      end

      private def raise_for_response(response)
        status = response.status.to_i
        return if status >= 200 && status < 300

        body = parse_json(response.body)
        message = body["message"].to_s
        error_type = nil
        if status == 401
          error_type = "unauthorized"
          message = "GitHub authorization expired or was revoked"
        elsif status == 404
          error_type = "not_found"
          message = "GitHub resource not found"
        elsif status == 403 && body["documentation_url"].to_s.include?("rate")
          error_type = "rate_limited"
        elsif status == 405
          error_type = "not_mergeable"
        elsif status == 403 && message.include?("not accessible by integration")
          error_type = "app_not_installed"
        elsif body["errors"].is_a?(Array)
          extra = body["errors"].map { |err| err.is_a?(Hash) ? err["message"].to_s : err.to_s }
                      .reject(&:empty?).join("; ")
          message = "#{message} (#{extra})" unless extra.empty?
        end
        message = "GitHub request failed (HTTP #{status})" if message.empty?
        raise Error.new(message, status: status, error_type: error_type)
      end

      private def parse_json(raw)
        text = raw.to_s.strip
        return {} if text.empty?
        parsed = JSON.parse(text)
        parsed.is_a?(Hash) || parsed.is_a?(Array) ? parsed : {}
      rescue JSON::ParserError
        {}
      end

      private def default_request(method, url, headers, body)
        uri = URI.parse(url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = OPEN_TIMEOUT
        http.read_timeout = READ_TIMEOUT
        klass = case method.to_s.upcase
                when "GET" then Net::HTTP::Get
                when "PUT" then Net::HTTP::Put
                else Net::HTTP::Post
                end
        req = klass.new(uri.request_uri)
        headers.each { |key, value| req[key] = value.to_s }
        req.body = body if body
        raw = http.request(req)
        text = raw.body.to_s
        raise Error.new("GitHub response too large", status: 502, error_type: "network") if text.bytesize > MAX_RESPONSE_BYTES
        Response.new(raw.code.to_i, raw.each_header.to_h, text)
      rescue Error
        raise
      rescue StandardError => e
        raise Error.new("GitHub request failed (#{e.class})", status: 502, error_type: "network")
      end

      # --- normalization ----------------------------------------------------

      private def normalize_item(node)
        repo_full = node.dig("repository", "nameWithOwner").to_s
        rollup = node.dig("commits", "nodes", 0, "commit", "statusCheckRollup")
        rollup_state = rollup.is_a?(Hash) ? rollup["state"] : nil
        {
          "id" => "#{repo_full}##{node['number']}",
          "repo" => repo_full,
          "number" => node["number"],
          "title" => node["title"].to_s,
          "url" => node["url"].to_s,
          "state" => normalize_state(node),
          "draft" => node["isDraft"] == true,
          "merged" => node["merged"] == true,
          "author" => normalize_user(node["author"]),
          "head_ref" => node["headRefName"].to_s,
          "base_ref" => node["baseRefName"].to_s,
          "additions" => node["additions"].to_i,
          "deletions" => node["deletions"].to_i,
          "changed_files" => node["changedFiles"].to_i,
          "comments_count" => node.dig("comments", "totalCount").to_i,
          "checks_state" => normalize_rollup_state(rollup_state),
          "review_decision" => normalize_review_decision(node["reviewDecision"]),
          "created_at" => node["createdAt"],
          "updated_at" => node["updatedAt"]
        }
      end

      private def normalize_merge_methods(repository)
        methods = []
        methods << "merge" if repository["mergeCommitAllowed"] == true
        methods << "squash" if repository["squashMergeAllowed"] == true
        methods << "rebase" if repository["rebaseMergeAllowed"] == true
        methods
      end

      private def normalize_state(node)
        return "merged" if node["merged"] == true || node["state"].to_s == "MERGED"
        return "closed" if node["state"].to_s == "CLOSED"
        "open"
      end

      private def normalize_user(user)
        if user.is_a?(Hash)
          {
            "login" => user["login"].to_s.empty? ? "ghost" : user["login"].to_s,
            "avatar_url" => user["avatarUrl"].to_s
          }
        else
          { "login" => "ghost", "avatar_url" => "" }
        end
      end

      private def normalize_review_decision(value)
        case value.to_s
        when "APPROVED" then "approved"
        when "CHANGES_REQUESTED" then "changes_requested"
        when "REVIEW_REQUIRED" then "review_required"
        end
      end

      private def normalize_rollup_state(value)
        case value.to_s
        when "SUCCESS" then "success"
        when "FAILURE", "ERROR" then "failure"
        when "PENDING", "EXPECTED" then "pending"
        end
      end

      private def normalize_review_requests(pr)
        nodes = pr.dig("reviewRequests", "nodes") || []
        nodes.map do |node|
          who = node["requestedReviewer"]
          next if who.nil?
          if who["__typename"] == "Team"
            label = who["name"].to_s.empty? ? who["slug"].to_s : who["name"].to_s
            { "type" => "team", "name" => label, "slug" => who["slug"].to_s, "avatar_url" => "" }
          else
            { "type" => "user", "login" => who["login"].to_s, "avatar_url" => who["avatarUrl"].to_s }
          end
        end.compact
      end

      private def normalize_reviews(pr)
        nodes = pr.dig("reviews", "nodes") || []
        nodes.map do |review|
          {
            "author" => normalize_user(review["author"]),
            "state" => review["state"].to_s.downcase,
            "body" => review["body"].to_s,
            "submitted_at" => review["submittedAt"]
          }
        end
      end

      private def normalize_comments(pr)
        nodes = pr.dig("comments", "nodes") || []
        nodes.map do |comment|
          {
            "author" => normalize_user(comment["author"]),
            "body" => comment["body"].to_s,
            "created_at" => comment["createdAt"]
          }
        end
      end

      private def normalize_checks(pr)
        rollup = pr.dig("commits", "nodes", 0, "commit", "statusCheckRollup")
        rollup = {} unless rollup.is_a?(Hash)
        contexts = rollup.dig("contexts", "nodes") || []
        items = contexts.map { |ctx| normalize_check_context(ctx) }.compact
        failed = items.count { |item| item["state"] == "failure" }
        pending = items.count { |item| item["state"] == "pending" }
        passed = items.count { |item| %w[success skipped neutral].include?(item["state"]) }
        state = if failed > 0
                  "failure"
                elsif pending > 0
                  "pending"
                elsif items.empty?
                  nil
                else
                  "success"
                end
        {
          "state" => state,
          "rollup_state" => normalize_rollup_state(rollup["state"]),
          "total" => items.size,
          "passed" => passed,
          "failed" => failed,
          "pending" => pending,
          "items" => items
        }
      end

      private def normalize_check_context(ctx)
        if ctx["__typename"] == "CheckRun"
          {
            "name" => ctx["name"].to_s,
            "state" => check_run_state(ctx["status"], ctx["conclusion"]),
            "url" => ctx["detailsUrl"].to_s
          }
        elsif ctx["__typename"] == "StatusContext"
          {
            "name" => ctx["context"].to_s,
            "state" => status_context_state(ctx["state"]),
            "url" => ctx["targetUrl"].to_s
          }
        end
      end

      private def check_run_state(status, conclusion)
        case conclusion.to_s
        when "SUCCESS"
          "success"
        when "FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"
          "failure"
        when "CANCELLED"
          "cancelled"
        when "NEUTRAL", "SKIPPED", "STALE"
          "skipped"
        else
          status.to_s == "COMPLETED" ? "neutral" : "pending"
        end
      end

      private def status_context_state(state)
        case state.to_s
        when "SUCCESS" then "success"
        when "FAILURE", "ERROR" then "failure"
        else "pending"
        end
      end
    end
  end
end
