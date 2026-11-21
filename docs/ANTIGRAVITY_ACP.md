# Antigravity ACP quota probe

Verified on 2026-11-21 with the installed official `agy acp` server, version
1.5.3, using its existing native sign-in.

The server initialized successfully and created a session. It advertised model
selection, modes, session management, authentication, and an Antigravity tier
metadata extension. The session returned the account plan and model list, but
no quota balances or reset times. Its advertised slash commands did not include
`usage` or `quota`.

A one-time `/usage` prompt was also tested. It was treated as an ordinary model
prompt, produced a normal assistant response, and returned session token counts.
It did not return subscription quotas. The reusable probe deliberately does not
repeat that prompt, invoke tools, or generate model responses.

## Repeat the capability check

Run `python3 commands/probe-antigravity-acp.py` with the official `agy` installed
and signed in through its own native flow. The probe uses a temporary workspace,
prints capability names rather than credentials or identity, and terminates the
server afterward. It does not modify the app's provider implementation.

## Integration decision

No verified ACP replacement is available for quota balances or reset times.
Burndown Bar therefore **removed** the desktop process CSRF-token Connect API
scraper and replaced it with an **on-demand official `agy acp` integration**
(`AntigravityACPClient`):

- Runs only when the user explicitly clicks **Refresh** or **Check Antigravity ACP sign-in** (skipped during background timer polls).
- Invokes the official installed `agy acp --disable-telemetry` binary over JSON-RPC (`initialize` and `session/new`) using its native sign-in, without reading credential files or sending model prompts.
- Displays the account tier/plan, default model, and available model count, and directs users to run `/usage` in the interactive `agy` CLI to inspect quota balances.

The documented interactive CLI `/usage` panel is a way for users to check quotas
manually. Its existence does not establish a structured ACP quota endpoint or
permission to wrap the terminal UI for background monitoring.

Sources:

- [Official ACP integration guide](https://antigravity.google/docs/ide/extensions/acp/)
- [Official CLI model quota command](https://antigravity.google/docs/cli/commands/usage/)
- [Official agent registry entry](https://github.com/agentclientprotocol/registry/blob/main/antigravity-acp/agent.json)
- [ACP schema: session usage describes tokens and cost](https://agentclientprotocol.com/protocol/v1/schema)
- [Forum clarification about the official ACP agent](https://discuss.ai.google.dev/t/192027/2)
