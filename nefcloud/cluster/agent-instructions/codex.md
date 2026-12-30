## Waiting in Codex

A command exiting cannot start a new turn. Keep this turn open while a PR, ops request or deploy you follow is pending, even when waiting for the user's sign-off.

Send the sign-off link in a progress update and continue waiting in this turn, even if approval is the only pending item. Do not send a final reply or ask the user to message you after signing off. If `agentctl wait` returns other news first, handle it and keep the pending approval in the next wait.

Start `agentctl wait` with `exec_command` and keep its session ID if it returns one. You can do other work meanwhile. When ready to wait, use `write_stdin` on that session with empty input and a long timeout (`yield_time_ms: 300000`). If the session is still running, keep waiting on the same ID. Where available, loop over quiet waits inside the tool call to avoid extra model calls. Collect the output even if the command already exited. Act on the result and start the next wait for any remaining items.
