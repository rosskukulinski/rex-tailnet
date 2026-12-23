-- Add these lines to your Rex config, ~/.config/rex/init.lua, next to
-- tailnet.lua. install.sh adds them for you.

-- Runs tailnet.lua as a block plugin.
rex.plugin{ name = "tailnet", module = "tailnet" }

-- "Open Tailnet" in the command palette, and on a key if you bind one.
rex.action{
  name = "tailnet_open",
  title = "Open Tailnet",
  description = "Show your Tailscale tailnet in a split beside this pane.",
  category = "Tailscale",
  keywords = "tailscale tailnet peers devices hosts",
  run = function(ctx)
    local ok, err = rex.session.new_split{
      session_id = ctx.session_id,
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      focus = true,
      layout = rex.layout.block{ flavor = "io.github.rosskukulinski.tailnet.peers" },
    }
    if not ok then error(err) end
  end,
}

-- For example, Ctrl+B then T:
-- rex.bind("ctrl+b>t", "tailnet_open")
