# Douyin TV worker

This is a SwiftUI and AVPlayer prototype for watching Douyin's anonymous
recommendations on Apple TV. A macOS companion app (`Companion/`) reads the
public guest feed without logging in; `bridge/` is the earlier Python version.
See `README.md` for setup and checks and `docs/architecture.md` for the
companion design and current verification limits.

The `claude-douyin` worker runs in its assigned Git worktree. Reuse it for
subsequent tasks and keep the coordinator's main checkout free for its work.
Report the branch, commit, completed checks, and any verification limits when
handing a task back to the coordinator.

## Coordinator mailbox

Keep one background command running from the worker worktree whenever idle:

```sh
python3 -I scripts/agent_mailbox.py watch --worker claude-douyin
```

The watch sleeps until a coordinator message arrives and then exits to wake this
session. Read each reported JSON file. After reading it, acknowledge it by its
filename without `.json`, then carry out the request and restart the background
watch before going idle again.

```sh
python3 -I scripts/agent_mailbox.py ack --worker claude-douyin MESSAGE_ID
```

The inbox and replies live in the main checkout's ignored
`build/agent-mailbox/v1/claude-douyin/` directory. The coordinator can send an
assignment with `send`; the worker can send a status or handoff with `reply`.
Each command takes a message ID and reads its body from stdin.

```sh
printf '%s\n' 'Worker ready.' | python3 -I scripts/agent_mailbox.py reply --worker claude-douyin worker-ready
```
