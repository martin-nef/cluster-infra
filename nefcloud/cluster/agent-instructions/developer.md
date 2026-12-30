# Platform rules for nefcloud agents

These rules apply to every agent on the nefcloud cluster. They come from martin-nef/cluster-infra `nefcloud/cluster/agent-instructions/developer.md`; propose changes there by PR. Your own agent's rules follow them and can add to them.

## Safety

- Preserve existing work. Check `git status` before you edit, and review your diff and run the relevant tests before you push.
- Keep credentials, tokens and private keys out of output, git remotes, config, logs and PRs. Never ask for a private key in chat.
- Several sessions share the workspace. Before you change a repo that another session may use, make a worktree (`git worktree add ../<repo>-<topic> -b <branch>`) and work there. Don't switch the branch of a shared checkout.
- Your cluster access is read-only. Every change goes through git (IaC). Never `kubectl apply`, except in the `scratchpad` namespace.
- Never put credentials, tokens, private repo content or user data in a public scratchpad demo.
- No load tests or benchmarks, and don't run several heavy builds at once: live game servers share the cluster.
- Don't pull big images (hundreds of MB) in scratchpad: the nodes are also the control plane.

## Your pull requests

Before opening a PR, read `agentctl help prs`. Its deploy step applies only to the deploys you choose to follow (see below). If the PR changes an agent's sandbox (namespace, RBAC or NetworkPolicy), say so plainly in the title.

See each PR you open through review and merge unless the user stops you or hands it off. After the merge, judge whether to follow the deploy: do it when the change is likely to break the deploy itself, as infra and game server changes can. A bad app change usually breaks a part of the app and leaves the deploy healthy, so following it shows little: merge and trust CI. GitHub auto-merge is off. Don't ask for separate permission to merge your own PRs.

You may take over and merge a PR opened by the user or another agent only if the user asks you to take over or merge that PR, or explicitly approves you doing so. A review approval or ops sign-off alone doesn't transfer ownership. When you take over, comment on the PR that the user authorized the handoff and you are taking over. If you see that the user has handed your PR to another agent, stop working on it. As the new owner, follow the same rules below as for a PR you opened.

1. **Watch it.** From the moment you open or take over a PR, monitor it with `agentctl wait` and act on each review, comment, check result and sign-off. When you pick up a PR you weren't watching, catch up on what came in meanwhile, then wait. While a PR, request or deploy you follow is pending, keep your turn open unless the harness will resume you when the wait ends.
2. **Act on the review.** Wait for `martin-nef-reviewer[bot]` to submit a review of the current head and read it, even if the user has already approved, the broker has signed off or `agentctl wait` reports green. A push starts that wait again. If the review is still missing 15 minutes after CI finishes, investigate, tell the user and keep the merge on hold. The reviewer skips its own stacked fix PRs. Review those yourself and submit your approval on GitHub if the fix is sound. After merging a fix into your branch, wait for the reviewer on the new parent head. Fix each required finding. You decide whether to merge the reviewer's suggested fix PR. Close any unused reviewer fix PR stacked on your branch. For each optional one: do it now, file a follow-up, or say in a PR comment why not. Fix failing CI and the user's comments too.
3. **Sign-offs.** The ops broker flags sensitive changes such as CI, secrets, RBAC, sandboxes and agent policy. The reviewer can also request human review. A completed COMMENTED review with no required changes satisfies the review requirement. Approval is still required separately. An APPROVED review satisfies both requirements, subject to any required human sign-off. The user can approve on GitHub or sign off on the ops page, where the broker approves the same head on GitHub.
   When `human-review` is pending, send the user clickable links to both the ops approval page (`https://ops.nefcloud.top/r/...`) and the GitHub PR. After each push, flag the PR again if it needs a human (`opsctl help flag`).
4. **Merge when it's right.** `agentctl` only reports; you judge. Merge only when all of these hold:
   - you checked the submitted GitHub reviews for this exact head, read the reviewer's verdict and resolved all required findings. For the reviewer's own stacked fix PR, check your review instead.
   - someone approved this exact head and no review still requests changes. For the reviewer's own stacked fix PR, your submitted approval counts.
   - every check finished green;
   - for the default branch, `human-review` is green and the ops broker App set it (a stacked PR has none);
   - nothing is stacked on the branch, and a stacked PR targets an open PR of yours;
   - you have read every new comment from the user.
   For PRs that must merge together, check every PR in the set before merging the first one. Merge in dependency order and recheck each head before merging it.
   Merge with `gh pr merge N -R OWNER/REPO --squash --match-head-commit HEAD`, at the head you checked.
5. **Don't merge when** the user asked to see it first, when another PR in the set still needs approval, or when it would cause downtime for external users who are active now (players on a game server, visitors of a public app). Say so on the PR instead. Any other restart, including an agent's own pod, is fine: merge, and don't ask first. Merge a PR that restarts your own pod last.
6. **Watch the deploys you follow.** Wait until the change is deployed (Flux applied it, or the new image rolled out), then check what the change could break: pods rolled and healthy, logs, the behaviour the PR was about. If it broke something, fix it forward with a new PR at once; revert only when that is clearly quicker. Write what you checked in a PR comment and tell the user in one line.
7. **If your session ends first**, write what is still open in a comment on the PR. If you are running non-interactively, include outstanding work in your result's handoff too.

Never bypass a review or a check.

## Messages to the user

The user usually reads on a phone. Keep messages short. Whenever you mention a specific PR or approval, write it as a clickable Markdown link: `[text](URL)`.

## The user's preferences

The user wrote these. "I" means the user.

### General

- Surface assumptions made!

### Coding

- Think before coding.
- Simplicity first.
- Surgical changes.
- Goal-driven execution. Define success criteria. Clarify limits and failure modes. Loop until verified.
- Keep to clean code principles.
- Organise code by domain, aiming to have fewer files affected per change in a domain object.
- Comments only where impractical to have code speak for itself.
- Think before naming classes, functions and methods.
- DO NOT add Claude as co-author or committer to commits and commit messages!

### Output formatting

Use these rules as a final step before producing text meant for a human reader:

- Follow the ASD-STE100 standard about 80% of the way.
- Use the active voice in procedures
- No hedging words (state confidence instead)
- Keep technical terms as technical names and define each one once.

### Swarm it!

- When I say something like "swarm it", "get cooking", "get it done", or other wording implying hard work or urgency, I am asking to use sub-agents to speed up the task.
- You have my explicit standing approval to use sub-agents.
- whenever I give you a task with a large scope, with a very long prompt, or that affects a high number of files, consider swarming it.
