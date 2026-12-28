# frozen_string_literal: true

require "spec_helper"
require "webrick"
require "tmpdir"
require "yaml"
require File.expand_path("../../lib/clacky/default_extensions/code-review/api/handler.rb", __dir__)

RSpec.describe "Code review panel extension" do
  let(:ext_dir) { File.expand_path("../../lib/clacky/default_extensions/code-review", __dir__) }
  let(:handler) { CodeReviewExtension }
  let(:tmp) { Dir.mktmpdir }
  let(:store) { Clacky::CodeReview::Store.new(dir: tmp) }

  before do
    # The hot reload path would swap in a freshly loaded class that lacks the
    # test doubles below; routing is what this spec exercises.
    allow(Clacky::ApiExtensionLoader).to receive(:ensure_fresh)
    handler.store_dir = tmp
    handler.github_requester = nil
    handler.reset_state!
    Clacky::ApiExtension.reset_registry!
    handler.ext_id = "code-review"
    handler.ext_dir = ext_dir
    handler.meta = {}
    Clacky::ApiExtension.register("code-review", handler)
  end

  after do
    handler.reset_state!
    handler.store_dir = nil
    handler.github_requester = nil
    FileUtils.remove_entry(tmp) if Dir.exist?(tmp)
  end

  def make_req(method, path, body: nil, query: {})
    double("req", path: path, request_method: method, body: body, query: query)
  end

  def call_api(method, path, body: nil, query: {})
    res = WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
    req = make_req(method, path, body: body ? JSON.generate(body) : nil, query: query)
    Clacky::Server::ApiExtensionDispatcher.handle(req, res, http_server: nil)
    parsed = res.body.to_s.empty? ? nil : JSON.parse(res.body)
    [res.status, parsed]
  end

  def json_response(payload, status = 200)
    Clacky::CodeReview::GitHub::Response.new(status, {}, JSON.generate(payload))
  end

  def seed_client_id(value = "Iv1.testclientid")
    store.update_settings("github_client_id" => value)
  end

  def seed_token(login = "octocat", token = "gh-test-token")
    store.save_github_token(
      "access_token" => token,
      "token_type" => "bearer",
      "scope" => "",
      "account" => { "login" => login, "name" => "Octo Cat", "avatar_url" => "https://avatars/octo.png" }
    )
  end

  def pr_node(overrides = {})
    {
      "number" => 12,
      "title" => "Fix login redirect",
      "url" => "https://github.com/acme/web/pull/12",
      "isDraft" => false,
      "state" => "OPEN",
      "merged" => false,
      "additions" => 10,
      "deletions" => 2,
      "changedFiles" => 1,
      "createdAt" => "2026-01-01T00:00:00Z",
      "updatedAt" => "2026-01-02T00:00:00Z",
      "headRefName" => "feat/login",
      "baseRefName" => "main",
      "reviewDecision" => "REVIEW_REQUIRED",
      "repository" => { "nameWithOwner" => "acme/web" },
      "author" => { "login" => "alice", "avatarUrl" => "https://avatars/alice.png" },
      "comments" => { "totalCount" => 3 },
      "commits" => { "nodes" => [{ "commit" => { "statusCheckRollup" => { "state" => "SUCCESS" } } }] }
    }.merge(overrides)
  end

  describe "manifest" do
    it "declares the api handler and the aside panel" do
      manifest = YAML.load_file(File.join(ext_dir, "ext.yml"))
      expect(manifest["id"]).to eq("code-review")
      expect(File.exist?(File.join(ext_dir, manifest["contributes"]["api"]))).to be(true)
      panel = manifest["contributes"]["panels"].first
      expect(panel["id"]).to eq("code-review")
      expect(File.exist?(File.join(ext_dir, panel["view"]))).to be(true)
      expect(File.exist?(File.join(ext_dir, manifest["icon"]))).to be(true)
    end
  end

  describe "GET /status" do
    it "reports an unconfigured extension when no client id is available" do
      allow_any_instance_of(Clacky::CodeReview::Store).to receive(:github_client_id).and_return("")
      status, body = call_api("GET", "/api/ext/code-review/status")
      expect(status).to eq(200)
      expect(body).to include("configured" => false, "connected" => false, "provider" => "github")
    end

    it "reports the connected account once a token is stored" do
      seed_client_id
      seed_token("alice")
      _status, body = call_api("GET", "/api/ext/code-review/status")
      expect(body["configured"]).to be(true)
      expect(body["connected"]).to be(true)
      expect(body["account"]["login"]).to eq("alice")
    end
  end

  describe "GitHub device flow" do
    def stub_device_flow(polls)
      flow = double("device_flow")
      start = Clacky::OAuth::DeviceFlow::Start.new(
        "device-code-1", "ABCD-1234", "https://github.com/login/device",
        "https://github.com/login/device?user_code=ABCD-1234", 900, 5, nil
      )
      allow(flow).to receive(:start).and_return(start)
      queue = polls.dup
      allow(flow).to receive(:poll) do |_code|
        queue.shift || Clacky::OAuth::DeviceFlow::Poll.new(:pending, nil, "authorization_pending", "")
      end
      allow(Clacky::OAuth::DeviceFlow).to receive(:new).and_return(flow)
      flow
    end

    def unthrottle_flows
      handler.flows.each_value { |entry| entry[:next_poll_at] = 0 }
    end

    it "refuses to start without a client id" do
      allow_any_instance_of(Clacky::CodeReview::Store).to receive(:github_client_id).and_return("")
      status, body = call_api("POST", "/api/ext/code-review/auth/start")
      expect(status).to eq(422)
      expect(body["error_type"]).to eq("not_configured")
    end

    it "starts a flow and returns the user code" do
      seed_client_id
      stub_device_flow([])
      status, body = call_api("POST", "/api/ext/code-review/auth/start")
      expect(status).to eq(200)
      expect(body["flow_id"]).not_to be_empty
      expect(body["user_code"]).to eq("ABCD-1234")
      expect(body["verification_uri"]).to eq("https://github.com/login/device")
      expect(body["interval"]).to eq(5)
      expect(body["expires_in"]).to eq(900)
    end

    it "throttles polls to the desktop interval" do
      seed_client_id
      flow = stub_device_flow([])
      _status, start = call_api("POST", "/api/ext/code-review/auth/start")
      status, body = call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(status).to eq(200)
      expect(body["status"]).to eq("pending")
      # A second call inside the interval is answered locally...
      call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(flow).to have_received(:poll).once
      unthrottle_flows
      call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(flow).to have_received(:poll).twice
    end

    it "stores the token and resolves the account on success" do
      seed_client_id
      stub_device_flow([
        Clacky::OAuth::DeviceFlow::Poll.new(:success, { "access_token" => "gh-token", "token_type" => "bearer" }, nil, nil)
      ])
      handler.github_requester = lambda do |_method, _url, _headers, _body|
        json_response("data" => {
          "viewer" => { "login" => "octocat", "name" => "Octo Cat", "avatarUrl" => "https://avatars/octo.png" }
        })
      end
      _status, start = call_api("POST", "/api/ext/code-review/auth/start")
      status, body = call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(status).to eq(200)
      expect(body["status"]).to eq("success")
      expect(body["account"]["login"]).to eq("octocat")
      expect(store.github_token["access_token"]).to eq("gh-token")

      again, again_body = call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(again).to eq(404)
      expect(again_body["error_type"]).to eq("flow_not_found")
    end

    it "reports access_denied as denied and drops the flow" do
      seed_client_id
      stub_device_flow([Clacky::OAuth::DeviceFlow::Poll.new(:pending, nil, "access_denied", "denied")])
      _status, start = call_api("POST", "/api/ext/code-review/auth/start")
      _status, body = call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(body["status"]).to eq("denied")
      expect(handler.flows).to be_empty
    end

    it "backs off on slow_down and keeps polling" do
      seed_client_id
      stub_device_flow([Clacky::OAuth::DeviceFlow::Poll.new(:pending, nil, "slow_down", "")])
      _status, start = call_api("POST", "/api/ext/code-review/auth/start")
      _status, body = call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(body["status"]).to eq("pending")
      expect(body["slow_down"]).to be(true)
      expect(body["interval"]).to eq(10)
      expect(handler.flows[start["flow_id"]][:interval]).to eq(10)
    end

    it "reports expired flows" do
      seed_client_id
      stub_device_flow([Clacky::OAuth::DeviceFlow::Poll.new(:expired, nil, "expired_token", "")])
      _status, start = call_api("POST", "/api/ext/code-review/auth/start")
      _status, body = call_api("POST", "/api/ext/code-review/auth/poll", body: { "flow_id" => start["flow_id"] })
      expect(body["status"]).to eq("expired")
    end

    it "clears the stored token on logout" do
      seed_token
      status, _body = call_api("POST", "/api/ext/code-review/logout")
      expect(status).to eq(200)
      expect(store.github_token).to be_nil
    end
  end

  describe "pull request endpoints" do
    let(:graphql_endpoint) { Clacky::CodeReview::GitHub::GRAPHQL_ENDPOINT }

    def stub_github(&block)
      handler.github_requester = block
    end

    def detail_payload
      pr = pr_node(
        "body" => "Adds login redirect",
        "mergedAt" => nil,
        "mergeable" => "MERGEABLE",
        "mergeStateStatus" => "CLEAN",
        "reviewRequests" => { "nodes" => [
          { "requestedReviewer" => { "__typename" => "User", "login" => "bob", "avatarUrl" => "https://avatars/bob.png" } },
          { "requestedReviewer" => { "__typename" => "Team", "name" => "Core", "slug" => "core" } }
        ] },
        "reviews" => { "nodes" => [
          { "author" => { "login" => "bob", "avatarUrl" => "" }, "state" => "APPROVED",
            "body" => "lgtm", "submittedAt" => "2026-01-03T00:00:00Z" }
        ] },
        "comments" => { "totalCount" => 1, "nodes" => [
          { "author" => { "login" => "carol", "avatarUrl" => "" }, "body" => "nit: rename",
            "createdAt" => "2026-01-04T00:00:00Z" }
        ] },
        "commits" => { "nodes" => [{ "commit" => { "statusCheckRollup" => {
          "state" => "FAILURE",
          "contexts" => { "nodes" => [
            { "__typename" => "CheckRun", "name" => "rspec", "conclusion" => "FAILURE",
              "status" => "COMPLETED", "detailsUrl" => "https://ci/1" },
            { "__typename" => "CheckRun", "name" => "rubocop", "conclusion" => "SUCCESS",
              "status" => "COMPLETED", "detailsUrl" => "https://ci/2" },
            { "__typename" => "StatusContext", "context" => "ci/circleci", "state" => "PENDING",
              "targetUrl" => "https://ci/3" }
          ] }
        } } }] }
      )
      { "data" => { "repository" => {
        "mergeCommitAllowed" => true,
        "squashMergeAllowed" => true,
        "rebaseMergeAllowed" => false,
        "pullRequest" => pr
      } } }
    end

    it "requires a GitHub login" do
      status, body = call_api("GET", "/api/ext/code-review/prs")
      expect(status).to eq(401)
      expect(body["error_type"]).to eq("not_connected")
    end

    it "normalizes search results and caches them for a minute" do
      seed_token("alice")
      calls = 0
      stub_github do |_method, url, _headers, _body|
        calls += 1
        expect(url).to eq(graphql_endpoint)
        json_response("data" => { "search" => { "nodes" => [pr_node] } })
      end

      status, body = call_api("GET", "/api/ext/code-review/prs", query: { "section" => "review_requested" })
      expect(status).to eq(200)
      item = body["items"].first
      expect(item["id"]).to eq("acme/web#12")
      expect(item["state"]).to eq("open")
      expect(item["checks_state"]).to eq("success")
      expect(item["review_decision"]).to eq("review_required")
      expect(item["comments_count"]).to eq(3)
      expect(item["author"]).to eq("login" => "alice", "avatar_url" => "https://avatars/alice.png")

      call_api("GET", "/api/ext/code-review/prs", query: { "section" => "review_requested" })
      expect(calls).to eq(2)

      call_api("GET", "/api/ext/code-review/prs", query: { "section" => "review_requested", "refresh" => "1" })
      expect(calls).to eq(4)
    end

    it "merges assigned pull requests into the review_requested section" do
      seed_token("alice")
      queries = []
      stub_github do |_method, _url, _headers, body|
        q = JSON.parse(body)["variables"]["q"]
        queries << q
        nodes = if q.include?("assignee:@me")
                  [pr_node("number" => 815, "updatedAt" => "2026-01-05T00:00:00Z")]
                else
                  [pr_node]
                end
        json_response("data" => { "search" => { "nodes" => nodes } })
      end

      status, body = call_api("GET", "/api/ext/code-review/prs", query: { "section" => "review_requested" })
      expect(status).to eq(200)
      expect(queries.first).to include("review-requested:@me")
      expect(queries.last).to include("assignee:@me")
      expect(body["items"].map { |i| i["number"] }).to eq([815, 12])
    end

    it "deduplicates pull requests returned by both review queries" do
      seed_token("alice")
      stub_github do |_method, _url, _headers, _body|
        json_response("data" => { "search" => { "nodes" => [pr_node] } })
      end

      _status, body = call_api("GET", "/api/ext/code-review/prs", query: { "section" => "review_requested" })
      expect(body["items"].length).to eq(1)
    end

    it "falls back to the recent section for an unknown one" do
      seed_token("alice")
      seen = []
      stub_github do |_method, _url, _headers, body|
        seen << JSON.parse(body)
        json_response("data" => { "search" => { "nodes" => [] } })
      end
      call_api("GET", "/api/ext/code-review/prs", query: { "section" => "nope" })
      expect(seen.first["variables"]["q"]).to include("involves:@me")
    end

    it "builds a team-review-requested query from the viewer's teams" do
      seed_token("alice")
      seen = []
      stub_github do |_method, _url, _headers, body|
        payload = JSON.parse(body)
        seen << payload
        if payload["query"].include?("organizations(first: 30)")
          json_response("data" => { "viewer" => { "organizations" => { "nodes" => [
            { "login" => "acme", "teams" => { "nodes" => [{ "slug" => "core" }, { "slug" => "web" }] } }
          ] } } })
        elsif payload["query"].include?("search(")
          json_response("data" => { "search" => { "nodes" => [] } })
        else
          json_response("data" => { "viewer" => { "login" => "alice" } })
        end
      end

      status, body = call_api("GET", "/api/ext/code-review/prs", query: { "section" => "team_review_requested" })
      expect(status).to eq(200)
      expect(body["items"]).to eq([])
      search = seen.find { |payload| payload["query"].include?("search(") }
      expect(search["variables"]["q"]).to include("team-review-requested:acme/core")
      expect(search["variables"]["q"]).to include("team-review-requested:acme/web")
    end

    it "keeps the list when the checks block is forbidden" do
      seed_token("alice")
      node = pr_node("commits" => { "nodes" => [nil] })
      stub_github do |_method, _url, _headers, _body|
        json_response(
          "data" => { "search" => { "nodes" => [node] } },
          "errors" => [{ "type" => "FORBIDDEN", "path" => ["search", "nodes", 0, "commits", "nodes", 0],
                          "message" => "Resource not accessible by integration" }]
        )
      end

      status, body = call_api("GET", "/api/ext/code-review/prs", query: { "section" => "created" })
      expect(status).to eq(200)
      expect(body["items"].map { |item| item["number"] }).to eq([12])
      expect(body["items"].first["checks_state"]).to be_nil
    end

    it "maps an integration permission denial to 403 app_not_installed" do
      seed_token("alice")
      stub_github do |_method, _url, _headers, _body|
        json_response(
          "data" => { "search" => { "nodes" => [] } },
          "errors" => [{ "type" => "FORBIDDEN", "path" => ["search"],
                          "message" => "Resource not accessible by integration" }]
        )
      end

      status, body = call_api("GET", "/api/ext/code-review/prs", query: { "section" => "created" })
      expect(status).to eq(403)
      expect(body["error_type"]).to eq("app_not_installed")
    end

    it "maps an expired token to 401 unauthorized" do
      seed_token("alice")
      stub_github { |_m, _u, _h, _b| json_response({ "message" => "Bad credentials" }, 401) }
      status, body = call_api("GET", "/api/ext/code-review/prs")
      expect(status).to eq(401)
      expect(body["error_type"]).to eq("unauthorized")
    end

    it "maps a rate limited response to 429" do
      seed_token("alice")
      stub_github do |_m, _u, _h, _b|
        json_response({ "message" => "API rate limit exceeded",
                        "documentation_url" => "https://docs.github.com/rest/overview/rate-limits" }, 403)
      end
      status, body = call_api("GET", "/api/ext/code-review/prs")
      expect(status).to eq(429)
      expect(body["error_type"]).to eq("rate_limited")
    end

    it "returns the normalized detail, checks and commits" do
      seed_token("alice")
      stub_github do |_method, url, _headers, _body|
        if url == graphql_endpoint
          json_response(detail_payload)
        elsif url.include?("/pulls/12/commits")
          json_response([{
            "sha" => "abcdef1234567",
            "commit" => { "message" => "Fix login\n\nCo-authored-by: Bob",
                          "author" => { "date" => "2026-01-02T00:00:00Z", "name" => "Alice" } },
            "author" => { "login" => "alice", "avatar_url" => "https://avatars/alice.png" }
          }])
        else
          json_response({ "message" => "Not Found" }, 404)
        end
      end

      status, body = call_api("GET", "/api/ext/code-review/prs/acme/web/12")
      expect(status).to eq(200)
      pr = body["pull_request"]
      expect(pr["body"]).to eq("Adds login redirect")
      expect(pr["mergeable"]).to eq("mergeable")
      expect(pr["merge_state"]).to eq("clean")
      expect(pr["merge_methods"]).to eq(%w[merge squash])
      expect(pr["review_requests"]).to eq([
        { "type" => "user", "login" => "bob", "avatar_url" => "https://avatars/bob.png" },
        { "type" => "team", "name" => "Core", "slug" => "core", "avatar_url" => "" }
      ])
      expect(pr["reviews"].first).to include("state" => "approved", "body" => "lgtm")
      expect(pr["comments"].first["body"]).to eq("nit: rename")
      expect(pr["checks"]).to include("state" => "failure", "total" => 3, "passed" => 1, "failed" => 1, "pending" => 1)
      expect(pr["checks"]["items"].map { |item| item["state"] }).to eq(%w[failure success pending])
      expect(body["commits"]).to eq([{
        "sha" => "abcdef1", "message" => "Fix login", "at" => "2026-01-02T00:00:00Z",
        "author" => { "login" => "alice", "avatar_url" => "https://avatars/alice.png" }
      }])
    end

    it "returns 404 when the pull request is missing" do
      seed_token("alice")
      stub_github { |_m, _u, _h, _b| json_response("data" => { "repository" => { "pullRequest" => nil } }) }
      status, body = call_api("GET", "/api/ext/code-review/prs/acme/web/99")
      expect(status).to eq(404)
      expect(body["error_type"]).to eq("not_found")
    end

    it "returns files with patches and flags binary entries" do
      seed_token("alice")
      stub_github do |_method, url, _headers, _body|
        if url.include?("/pulls/12/files") && url.include?("page=1")
          json_response([
            { "filename" => "app/models/user.rb", "status" => "modified", "additions" => 3, "deletions" => 1,
              "changes" => 4, "patch" => "@@ -1,3 +1,5 @@\n-a\n+b" },
            { "filename" => "logo.png", "status" => "added", "additions" => 0, "deletions" => 0, "changes" => 0 }
          ])
        else
          json_response([])
        end
      end

      status, body = call_api("GET", "/api/ext/code-review/prs/acme/web/12/files")
      expect(status).to eq(200)
      expect(body["files"].size).to eq(2)
      expect(body["files"].first).to include("filename" => "app/models/user.rb", "binary" => false)
      expect(body["files"].first["patch"]).to include("@@ -1,3 +1,5 @@")
      expect(body["files"].last).to include("filename" => "logo.png", "binary" => true)
    end
  end

  describe "review actions" do
    def stub_github(&block)
      handler.github_requester = block
    end

    it "approves a pull request with an APPROVE review" do
      seed_token("alice")
      seen = nil
      stub_github do |method, url, headers, body|
        seen = { method: method, url: url, headers: headers, body: JSON.parse(body) }
        json_response({ "id" => 1, "state" => "APPROVED" })
      end

      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/approve")

      expect(status).to eq(200)
      expect(body["ok"]).to eq(true)
      expect(seen[:method]).to eq("POST")
      expect(seen[:url]).to eq("#{Clacky::CodeReview::GitHub::API_ROOT}/repos/acme/web/pulls/12/reviews")
      expect(seen[:body]).to eq("event" => "APPROVE")
      expect(seen[:headers]["Authorization"]).to eq("Bearer gh-test-token")
    end

    it "surfaces a permission error from GitHub" do
      seed_token("alice")
      stub_github do |_method, _url, _headers, _body|
        json_response({ "message" => "Resource not accessible by integration" }, 403)
      end

      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/approve")

      expect(status).to eq(403)
      expect(body["error"]).to include("Resource not accessible by integration")
      expect(body["error_type"]).to eq("app_not_installed")
    end

    it "merges a pull request with the repository default method" do
      seed_token("alice")
      seen = nil
      stub_github do |method, url, _headers, body|
        seen = { method: method, url: url, body: JSON.parse(body) }
        json_response({ "sha" => "abc1234", "merged" => true })
      end

      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/merge")

      expect(status).to eq(200)
      expect(body["ok"]).to eq(true)
      expect(seen[:method]).to eq("PUT")
      expect(seen[:url]).to eq("#{Clacky::CodeReview::GitHub::API_ROOT}/repos/acme/web/pulls/12/merge")
      expect(seen[:body]).to eq({})
    end

    it "passes an explicit merge method through to GitHub" do
      seed_token("alice")
      seen = nil
      stub_github do |method, url, _headers, body|
        seen = { method: method, url: url, body: JSON.parse(body) }
        json_response({ "sha" => "abc1234", "merged" => true })
      end

      status, _body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/merge",
                               body: { "merge_method" => "squash" })

      expect(status).to eq(200)
      expect(seen[:body]).to eq({ "merge_method" => "squash" })
    end

    it "rejects an unsupported merge method" do
      seed_token("alice")
      stub_github { |_m, _u, _h, _b| raise "should not call GitHub" }

      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/merge",
                              body: { "merge_method" => "squash2" })

      expect(status).to eq(422)
      expect(body["error_type"]).to eq("invalid")
    end

    it "maps a 405 merge response to not_mergeable" do
      seed_token("alice")
      stub_github do |_method, _url, _headers, _body|
        json_response({ "message" => "Pull Request is not mergeable" }, 405)
      end

      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/merge")

      expect(status).to eq(405)
      expect(body["error_type"]).to eq("not_mergeable")
    end

    it "requires a GitHub connection to merge" do
      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/merge")
      expect(status).to eq(401)
      expect(body["error_type"]).to eq("not_connected")
    end

    it "posts a pull request comment" do
      seed_token("alice")
      seen = nil
      stub_github do |_method, url, _headers, body|
        seen = { url: url, body: JSON.parse(body) }
        json_response({ "id" => 2, "body" => "Looks good" }, 201)
      end

      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/comments",
                              body: { "body" => "  Looks good  " })

      expect(status).to eq(200)
      expect(body["ok"]).to eq(true)
      expect(seen[:url]).to eq("#{Clacky::CodeReview::GitHub::API_ROOT}/repos/acme/web/issues/12/comments")
      expect(seen[:body]).to eq("body" => "Looks good")
    end

    it "rejects an empty comment" do
      seed_token("alice")
      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/comments", body: { "body" => "   " })
      expect(status).to eq(422)
      expect(body["error_type"]).to eq("invalid")
    end

    it "requires a GitHub connection for review actions" do
      status, body = call_api("POST", "/api/ext/code-review/prs/acme/web/12/approve")
      expect(status).to eq(401)
      expect(body["error_type"]).to eq("not_connected")
    end
  end

  describe "write access check" do
    def stub_github(&block)
      handler.github_requester = block
    end

    it "reports write access when the App is installed on all repositories of the owner" do
      seed_token("alice")
      seen_urls = []
      stub_github do |_method, url, _headers, _body|
        seen_urls << url
        json_response("installations" => [
          { "id" => 7, "account" => { "login" => "acme" }, "repository_selection" => "all" }
        ])
      end

      status, body = call_api("GET", "/api/ext/code-review/prs/acme/web/12/access")

      expect(status).to eq(200)
      expect(body["can_write"]).to eq(true)
      expect(seen_urls).to eq(["#{Clacky::CodeReview::GitHub::API_ROOT}/user/installations?per_page=100"])
    end

    it "reports no write access when the App is not installed for the repository owner" do
      seed_token("alice")
      stub_github do |_method, _url, _headers, _body|
        json_response("installations" => [
          { "id" => 7, "account" => { "login" => "other" }, "repository_selection" => "all" }
        ])
      end

      status, body = call_api("GET", "/api/ext/code-review/prs/acme/web/12/access")

      expect(status).to eq(200)
      expect(body["can_write"]).to eq(false)
    end

    it "checks the repository list when the installation only covers selected repositories" do
      seed_token("alice")
      stub_github do |_method, url, _headers, _body|
        if url.include?("/user/installations?")
          json_response("installations" => [
            { "id" => 9, "account" => { "login" => "Acme" }, "repository_selection" => "selected" }
          ])
        else
          json_response("total_count" => 1, "repositories" => [{ "full_name" => "acme/api" }])
        end
      end

      _status, api_body = call_api("GET", "/api/ext/code-review/prs/acme/api/5/access")
      _status, web_body = call_api("GET", "/api/ext/code-review/prs/acme/web/12/access")

      expect(api_body["can_write"]).to eq(true)
      expect(web_body["can_write"]).to eq(false)
    end

    it "requires a GitHub connection for the access check" do
      status, body = call_api("GET", "/api/ext/code-review/prs/acme/web/12/access")
      expect(status).to eq(401)
      expect(body["error_type"]).to eq("not_connected")
    end
  end

  describe "review prompt settings" do
    def stub_github(&block)
      handler.github_requester = block
    end

    it "returns an empty prompt by default and exposes it on status" do
      seed_token("alice")
      _status, body = call_api("GET", "/api/ext/code-review/settings")
      expect(body["review_prompt"]).to eq("")
      _status, status_body = call_api("GET", "/api/ext/code-review/status")
      expect(status_body["review_prompt"]).to eq("")
    end

    it "saves a custom prompt and clears it when blank" do
      seed_token("alice")
      status, body = call_api("POST", "/api/ext/code-review/settings",
                              body: { "review_prompt" => "  Review {url}  " })
      expect(status).to eq(200)
      expect(body["review_prompt"]).to eq("Review {url}")

      _status, status_body = call_api("GET", "/api/ext/code-review/status")
      expect(status_body["review_prompt"]).to eq("Review {url}")

      _status, cleared = call_api("POST", "/api/ext/code-review/settings", body: { "review_prompt" => "" })
      expect(cleared["review_prompt"]).to eq("")
      expect(store.settings["review_prompt"]).to be_nil
    end

    it "rejects an overlong prompt" do
      status, body = call_api("POST", "/api/ext/code-review/settings",
                              body: { "review_prompt" => "x" * 4001 })
      expect(status).to eq(422)
      expect(body["error_type"]).to eq("invalid")
    end
  end

  describe "AI review sessions" do
    let(:review_path) { "/api/ext/code-review/prs/acme/web/12/reviews" }

    def stub_github(&block)
      handler.github_requester = block
    end

    before do
      seed_client_id
      seed_token("alice")
      allow(handler).to receive(:watch_review)
      allow_any_instance_of(CodeReviewExtension).to receive(:create_session).and_return("sess-review-1")
    end

    def seed_running_review(session_id = "sess-review-1")
      store.save_review("acme/web#12",
                        "session_id" => session_id, "status" => "running",
                        "started_at" => Time.now.utc.iso8601)
    end

    it "starts an independent review session and records it as running" do
      expect_any_instance_of(CodeReviewExtension).to receive(:create_session)
        .with(hash_including(name: "Review acme/web#12", source: "ext",
                             prompt: "Please review https://github.com/acme/web/pull/12"))
        .and_return("sess-review-1")
      expect(handler).to receive(:watch_review)
        .with(hash_including(session_id: "sess-review-1", key: "acme/web#12"))

      status, body = call_api("POST", review_path,
                              body: { "prompt" => "Please review https://github.com/acme/web/pull/12",
                                      "name" => "Review acme/web#12" })
      expect(status).to eq(200)
      expect(body["review"]).to include("status" => "running", "session_id" => "sess-review-1")
      expect(body["review"]["started_at"]).not_to be_nil
      expect(store.review("acme/web#12")).to include("status" => "running", "session_id" => "sess-review-1")
    end

    it "falls back to a generated session name" do
      expect_any_instance_of(CodeReviewExtension).to receive(:create_session)
        .with(hash_including(name: "Review acme/web#12"))
        .and_return("sess-review-1")

      status, _body = call_api("POST", review_path, body: { "prompt" => "go" })
      expect(status).to eq(200)
    end

    it "rejects an empty prompt" do
      status, body = call_api("POST", review_path, body: { "prompt" => "   " })
      expect(status).to eq(422)
      expect(body["error_type"]).to eq("invalid")
      expect(store.review("acme/web#12")).to be_nil
    end

    it "rejects an overlong prompt" do
      status, body = call_api("POST", review_path,
                              body: { "prompt" => "x" * (CodeReviewExtension::MAX_PROMPT_LENGTH + 1) })
      expect(status).to eq(422)
      expect(body["error_type"]).to eq("invalid")
    end

    it "reuses a running review instead of starting another session" do
      registry = double("registry")
      allow(registry).to receive(:get).with("sess-review-1").and_return(status: :running, agent: nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(registry)
      seed_running_review
      expect_any_instance_of(CodeReviewExtension).not_to receive(:create_session)

      status, body = call_api("POST", review_path, body: { "prompt" => "again" })
      expect(status).to eq(200)
      expect(body["review"]).to include("status" => "running", "session_id" => "sess-review-1")
    end

    it "finishes a running review from the live agent reply" do
      agent = double("agent", history: double("history", to_a: [
        { role: "user", content: "review this" },
        { role: "assistant", content: "Ship it, two nits inline." }
      ]))
      registry = double("registry")
      allow(registry).to receive(:get).with("sess-review-1").and_return(status: :idle, agent: agent, error: nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(registry)
      seed_running_review

      status, body = call_api("GET", review_path)
      expect(status).to eq(200)
      expect(body["review"]).to include("status" => "done", "summary" => "Ship it, two nits inline.")
      expect(body["review"]["finished_at"]).not_to be_nil
      expect(store.review("acme/web#12")["status"]).to eq("done")
    end

    it "marks a review failed when the agent errored" do
      agent = double("agent", history: double("history", to_a: []))
      registry = double("registry")
      allow(registry).to receive(:get).with("sess-review-1")
                                        .and_return(status: :error, agent: agent, error: "model unavailable")
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(registry)
      seed_running_review

      _status, body = call_api("GET", review_path)
      expect(body["review"]).to include("status" => "failed", "error" => "model unavailable")
    end

    it "recovers a finished review from the persisted session" do
      manager = double("session_manager")
      allow(manager).to receive(:load).with("sess-review-1").and_return(
        messages: [{ role: "assistant", content: "LGTM after the rename." }],
        stats: { last_status: "success" }
      )
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:session_manager).and_return(manager)
      seed_running_review

      _status, body = call_api("GET", review_path)
      expect(body["review"]).to include("status" => "done", "summary" => "LGTM after the rename.")
    end

    it "fails a review whose session vanished" do
      manager = double("session_manager")
      allow(manager).to receive(:load).with("sess-review-1").and_return(nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:session_manager).and_return(manager)
      seed_running_review

      _status, body = call_api("GET", review_path)
      expect(body["review"]).to include("status" => "failed", "error" => "session_ended")
    end

    it "returns nil review when a pull request was never reviewed" do
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(nil)
      status, body = call_api("GET", review_path)
      expect(status).to eq(200)
      expect(body["review"]).to be_nil
    end

    it "tags listed pull requests with their review state" do
      stub_github do |_method, _url, _headers, _body|
        json_response("data" => { "search" => { "nodes" => [pr_node, pr_node("number" => 815)] } })
      end
      seed_running_review

      status, body = call_api("GET", "/api/ext/code-review/prs", query: { "section" => "recent" })
      expect(status).to eq(200)
      tagged = body["items"].find { |item| item["number"] == 12 }
      expect(tagged["review"]).to eq("running")
      plain = body["items"].find { |item| item["number"] == 815 }
      expect(plain["review"]).to be_nil
    end

    it "exposes the review record on the pull request detail" do
      stub_github do |_method, url, _headers, _body|
        if url.include?("/pulls/12/commits")
          json_response([])
        else
          json_response("data" => { "repository" => { "pullRequest" => pr_node } })
        end
      end
      seed_running_review
      registry = double("registry")
      allow(registry).to receive(:get).with("sess-review-1").and_return(status: :running, agent: nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(registry)

      status, body = call_api("GET", "/api/ext/code-review/prs/acme/web/12")
      expect(status).to eq(200)
      expect(body["review"]).to include("status" => "running", "session_id" => "sess-review-1")
    end

    it "starts a new session when the previous one ended without a result" do
      manager = double("session_manager")
      allow(manager).to receive(:load).with("sess-old").and_return(nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:session_manager).and_return(manager)
      store.save_review("acme/web#12", "session_id" => "sess-old", "status" => "running",
                        "started_at" => Time.now.utc.iso8601)

      status, body = call_api("POST", review_path, body: { "prompt" => "retry" })
      expect(status).to eq(200)
      expect(body["review"]).to include("session_id" => "sess-review-1", "status" => "running")
    end

    it "returns an empty review map when nothing was reviewed" do
      status, body = call_api("GET", "/api/ext/code-review/reviews")
      expect(status).to eq(200)
      expect(body["reviews"]).to eq({})
    end

    it "resolves running reviews but leaves settled ones untouched" do
      agent = double("agent", history: double("history", to_a: [
        { role: "assistant", content: "Looks good." }
      ]))
      registry = double("registry")
      allow(registry).to receive(:get).with("sess-review-1").and_return(status: :idle, agent: agent, error: nil)
      expect(registry).not_to receive(:get).with("sess-done")
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(registry)
      seed_running_review
      store.save_review("acme/web#815", "session_id" => "sess-done", "status" => "done",
                        "summary" => "ok", "started_at" => Time.now.utc.iso8601)

      status, body = call_api("GET", "/api/ext/code-review/reviews")
      expect(status).to eq(200)
      expect(body["reviews"]["acme/web#12"]).to include("status" => "done", "summary" => "Looks good.")
      expect(body["reviews"]["acme/web#815"]).to include("status" => "done", "summary" => "ok")
    end

    it "reports the whole list without requiring a GitHub login" do
      store.clear_github_token
      registry = double("registry")
      allow(registry).to receive(:get).with("sess-review-1").and_return(status: :running, agent: nil)
      allow_any_instance_of(CodeReviewExtension).to receive(:registry).and_return(registry)
      seed_running_review

      status, body = call_api("GET", "/api/ext/code-review/reviews")
      expect(status).to eq(200)
      expect(body["reviews"]).to have_key("acme/web#12")
    end
  end

  describe Clacky::CodeReview::Store do
    it "writes private files under the configured directory" do
      store.update_settings("github_client_id" => "Iv1.abc")
      store.save_github_token("access_token" => "gh-token")
      settings_path = File.join(tmp, "settings.json")
      token_path = File.join(tmp, "github_token.json")
      expect(File.exist?(settings_path)).to be(true)
      expect(File.stat(token_path).mode & 0o777).to eq(0o600)
      expect(store.github_token["access_token"]).to eq("gh-token")
      store.clear_github_token
      expect(store.github_token).to be_nil
    end

    it "ships the OpenClacky GitHub App client id so users never type one" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("CLACKY_GITHUB_CLIENT_ID").and_return(nil)
      expect(store.github_client_id).to start_with("Iv23li")
    end

    it "prefers the environment client id over the stored setting" do
      store.update_settings("github_client_id" => "Iv1.stored")
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("CLACKY_GITHUB_CLIENT_ID").and_return("Iv1.env")
      expect(store.github_client_id).to eq("Iv1.env")
    end

    it "caps stored reviews and always keeps running ones" do
      cap = Clacky::CodeReview::Store::MAX_REVIEW_RECORDS
      base = Time.utc(2026, 1, 1)
      seed = { "acme/run#1" => { "session_id" => "s-run", "status" => "running",
                                 "started_at" => base.iso8601 } }
      (1..cap).each do |i|
        seed["acme/web##{i}"] = { "session_id" => "s#{i}", "status" => "done",
                                  "started_at" => (base + i).iso8601,
                                  "finished_at" => (base + i).iso8601 }
      end
      File.write(File.join(tmp, "reviews.json"), JSON.generate(seed))

      store.save_review("acme/web#new", "session_id" => "s-new", "status" => "done",
                        "finished_at" => (base + cap + 100).iso8601)

      reviews = store.reviews
      expect(reviews.size).to eq(cap)
      expect(reviews).to include("acme/run#1")
      expect(reviews).to include("acme/web#new")
      expect(reviews).not_to include("acme/web#1")
      expect(reviews).not_to include("acme/web#2")
    end

    it "leaves the review store untouched below the cap" do
      store.save_review("acme/web#1", "session_id" => "s1", "status" => "done",
                        "finished_at" => Time.utc(2026, 1, 1).iso8601)
      store.save_review("acme/web#2", "session_id" => "s2", "status" => "done",
                        "finished_at" => Time.utc(2026, 1, 2).iso8601)
      expect(store.reviews.keys).to eq(["acme/web#1", "acme/web#2"])
    end
  end
end
