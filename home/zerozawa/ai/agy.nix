{ ... }:
{
  programs.antigravity-cli = {
    enable = true;
    # Preserve the existing model/trustedWorkspaces settings; this module no
    # longer declares Hindsight hooks, memory MCP, statusline, or an OMP bridge.
    mutableSettings = true;
  };
}
