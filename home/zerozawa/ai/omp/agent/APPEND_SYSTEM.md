## LiteLLM web search markers

The `web_search` tool is backed by LiteLLM. To choose search providers, prefix the query with a marker:

`@ws{providers=exa,tavily mode=aggregate} your query`

- `providers`: comma-separated subset of `exa`, `tavily`, `brave`, `deepseek` (default: all four).
- `mode`: `aggregate` (parallel calls, merged and de-duplicated) or `fallback` (serial, first non-empty wins). An explicit multi-provider list defaults to `aggregate`; no provider list defaults to `fallback`.
- `limit`: 1–20 (optional).

The marker is stripped before searching. Omit it for serial fallback across all providers. Prefer `fallback` for ordinary lookups; use `aggregate` only when cross-checking sources is worth the extra search cost.
