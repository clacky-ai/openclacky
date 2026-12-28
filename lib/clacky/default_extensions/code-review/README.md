## How to open

- Session side panel → the **Code Review** tab.
- Status: off by default. Turn it on from the extension manager (Extensions → All → Official → Code Review → enable).
- Connect your GitHub account once (browser device-code flow). After that the panel lists your pull requests across every repository you can see.

## How to use

### Browsing pull requests

Use the view menu at the top to switch section and density:

| Section | What it shows |
|---|---|
| Recent | Open pull requests you're involved in — opened, assigned, review requested, commented on or mentioned |
| Created by me | Pull requests you opened |
| Review requested | Pull requests waiting for your review |
| Team review requested | Pull requests waiting for a review from one of your teams |
| Recently merged | Recently merged pull requests you're involved in |

- **Density**: Detailed (default) adds comments count, branch info and timestamps; Compact shows just the title line.
- Your section and density choices are remembered locally.
- **Refresh** re-fetches the list from GitHub.

### Reading a pull request

- **Summary**: description, requested reviewers, check status, and the activity timeline (opened, commits, reviews, comments).
- **Changes**: file list with per-file diffs, expand all / collapse all.
- **Open on GitHub** jumps to the pull request in the browser.

### Working with a pull request

- **Approve** — approves on GitHub as your account; asks for confirmation first.
- **Comment** — posts a general comment (`⌘/Ctrl + Enter` to send).
- **Merge** — choose the merge method (repository default / merge commit / squash / rebase). Your last choice is remembered; methods the repository doesn't allow fall back to the repository default. Merge cannot be undone.

### AI review

- Click **Review** and the panel starts a private review in a separate session — you don't have to wait, and the result stays attached to the pull request.
- **View session** opens the full review conversation; **Review again** re-runs it; **Review prompt…** lets you customize the prompt (placeholders: `{url}`, `{repo}`, `{number}`, `{title}`).
- Reviews never modify code and never post anything to GitHub on your behalf.

## Notes

- Approve, comment and merge need the OpenClacky GitHub App installed on that repository. If it isn't, the panel shows an install link — installing requires admin rights on the repository or organization.
- **Disconnect** only removes the local token; revoke access from your GitHub account settings if you want it fully cut off.
- Because installing the App needs admin rights, you can review pull requests in your own repositories and organizations, but not in other people's open-source repositories.
