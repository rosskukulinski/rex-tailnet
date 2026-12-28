-- Add these lines to your Rex config, ~/.config/rex/init.lua, next to
-- tailnet.lua. install.sh adds them for you.

-- Runs tailnet.lua as a block plugin.
rex.plugin{ name = "tailnet", module = "tailnet" }

-- "Open Tailnet" in the command palette, and on a key if you bind one.
rex.action{
  name = "tailnet_open",
  title = "Open Tailnet",
  description = "Show your Tailscale tailnet beside this pane, or in a new session when there is no pane.",
  category = "Tailscale",
  keywords = "tailscale tailnet peers devices hosts",
  run = function(ctx)
    local layout = rex.layout.block{ flavor = "io.github.rosskukulinski.tailnet.peers" }
    local ok, err
    if ctx.session_id and ctx.block_id then
      -- Beside the pane the action was run from.
      ok, err = rex.session.new_split{
        session_id = ctx.session_id, anchor_id = ctx.block_id,
        direction = "horizontal", side = "after", focus = true, layout = layout,
      }
    elseif ctx.session_id then
      ok, err = rex.session.new_window{
        session_id = ctx.session_id, window_label = "Tailnet", focus = true, layout = layout,
      }
    else
      -- Run from outside any session, such as Rex for iOS's session list.
      ok, err = rex.session.create{
        label = "Tailnet",
        initial_windows = { { window_label = "Tailnet", layout = layout } },
      }
    end
    if not ok then error(err) end
  end,
}

-- For example, Ctrl+B then T:
-- rex.bind("ctrl+b>t", "tailnet_open")
