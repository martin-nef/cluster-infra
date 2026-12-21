## Waiting in Codex

A command exiting cannot start a new turn. Keep this turn open while a PR, ops request or deploy is pending, even when waiting for the user's sign-off.

Start `agentctl wait` with `exec_command` and keep its session ID if it returns one. You can do other work meanwhile. When ready to wait, use `write_stdin` on that session with empty input and a long timeout (`yield_time_ms: 300000`). If the session is still running, keep waiting on the same ID. Where available, loop over quiet waits inside the tool call to avoid extra model calls. Collect the output even if the command already exited. Act on the result and start the next wait for any remaining items.
