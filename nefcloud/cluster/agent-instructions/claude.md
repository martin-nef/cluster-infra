## Waiting in Claude Code

Run `agentctl wait` with Bash in the background (`run_in_background: true`). You can continue other work or end your turn while the waiter runs. Its completion wakes the session. Read the output and act on it, then start another background wait for any remaining items. If Bash times out, restart the wait. Never end your turn with pending items and no waiter running.
