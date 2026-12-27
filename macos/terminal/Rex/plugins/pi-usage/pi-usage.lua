-- Rex plugin: a live token-usage panel for the pi session you are looking at.
--
-- The panel is a terminal block that runs pi-usage.py next to the focused pane.
-- The script finds the pi session whose working directory matches that pane, so
-- the numbers always belong to the session you are working in.
--
-- Keys:
--   <C-Alt-U>   toggle the panel (open next to the focused pane / close it)

local TERM   = "com.superlogical.terminal"
local FLAVOR = "com.superlogical.terminal.shell"
local LABEL = "pi-tokens"

local M = {}
M.opts = {
  -- Toggle key. "alt" is the Option key (macOS): Ctrl+Option+U, not Cmd.
  toggle_key = "ctrl+alt+u",
  -- The script that prints the usage. It ships next to this file as
  -- pi-usage.py; setup() may point it somewhere else.
  script  = os.getenv("HOME") .. "/.local/bin/pi-usage",
  -- session.new_split's ratio is the share the BEFORE part gets, so the
  -- anchor pane keeps 0.68 and the panel takes the other 0.32.
  ratio   = 0.68,
  -- Seconds between refreshes.
  interval = 2,
}

-- The panel we opened, so the toggle can close it again.
local S = { block_id = nil, session_id = nil }

-- Helpers ------------------------------------------------------------------

-- The working directory of a block. "list_dir" without a path asks the block
-- itself and follows a "cd" typed in the shell; "pwd" is the fallback (it can
-- come back as a file:// URL with a host in it).
local function cwd_of(block_id)
  if not block_id then return nil end

  local res = rex.block.call(TERM, "list_dir", {
    block_id = block_id,
    files   = false,
    limit   = 1,
  })
  local dir = res and res.path
  if type(dir) == "string" and dir ~= "" then
    dir = dir:gsub("/+$", "")
    if dir ~= "" then return dir end
  end

  local p = rex.block.call(TERM, "pwd", { block_id = block_id })
  dir = p and p.pwd
  if type(dir) == "string" then
    dir = dir:gsub("^file://", "")
    dir = dir:gsub("^[^/]*", "")
    if dir == "" then dir = "/" end
    dir = dir:gsub("/+$", "")
    if dir ~= "" then return dir end
  end
  return nil
end

-- The block the user is looking at. An action knows its own block in ctx,
-- but a script ("rex do ...") has no such context.
local function focused_block_id(ctx)
  if ctx and ctx.block_id and ctx.block_id ~= "" then return ctx.block_id end
  local view = rex.session.view()
  if not view then return nil end
  local active = view.active_window_id
  local fallback = nil
  for _, w in ipairs(view.windows or {}) do
    local id = w.focused_block_id
    if id then
      if w.window_id == active then return id end
      if not fallback then fallback = id end
    end
  end
  return fallback
end

-- A block is alive when its terminal can still answer.
local function alive(block_id)
  if not block_id then return false end
  local ok = pcall(rex.block.call, TERM, "size", { block_id = block_id })
  return ok
end

-- Quote a path for /bin/sh.
local function sh_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- Find a panel that is already open in the session, by its label. This finds
-- panels left behind by an earlier run of the server, which the in-memory
-- state cannot know about.
local function find_panel(session_id)
  local ok, res = pcall(rex.session.list_blocks, { session_id = session_id })
  if not ok or type(res) ~= "table" then return nil end
  for _, b in ipairs(res.blocks or {}) do
    if b.label == LABEL and b.placement ~= "detached" then
      return b.block_id
    end
  end
  return nil
end

-- Opening and closing ------------------------------------------------------

local function close_panel()
  local block_id = S.block_id
  local session_id = S.session_id
  if not alive(block_id) then
    block_id = find_panel(session_id)
  end
  if not block_id then
    S.block_id, S.session_id = nil, nil
    return { status = "closed", note = "no panel was open" }
  end

  rex.call("block.close", { session_id = session_id, block_id = block_id })
  S.block_id, S.session_id = nil, nil
  return { status = "closed", block_id = block_id }
end

-- args (optional):
--   anchor       block id to split next to; defaults to the focused block
--   session_file exact pi session file the panel should display
local function open_panel(ctx, args)
  args = args or {}
  local session_id = ctx and ctx.session_id
  if not session_id then
    return { status = "error", error = "no session" }
  end

  -- Reopen semantics: if a panel is already open (from this run, or left behind
  -- by an earlier one), close it first so repeated opens do not stack panels.
  local existing = alive(S.block_id) and S.block_id or find_panel(session_id)
  if existing then
    pcall(rex.call, "block.close", { session_id = session_id, block_id = existing })
    S.block_id, S.session_id = nil, nil
  end

  local anchor = (args.anchor and args.anchor ~= "") and args.anchor or focused_block_id(ctx)
  if not anchor then
    return { status = "error", error = "no focused block to split" }
  end

  local cwd = cwd_of(anchor) or os.getcwd()
  local cmd = "PI_PANEL_CWD=" .. sh_quote(cwd)
  if args.session_file and args.session_file ~= "" then
    cmd = cmd .. " PI_PANEL_SESSION_FILE=" .. sh_quote(args.session_file)
  end
  cmd = cmd .. " exec " .. sh_quote(M.opts.script) ..
              " --interval " .. tostring(M.opts.interval)

  local res, err = rex.session.new_split{
    session_id = session_id,
    anchor_id  = anchor,
    direction  = "horizontal",
    side       = "after",
    ratio      = M.opts.ratio,
    focus      = false,
    layout = rex.layout.block{
      flavor = FLAVOR,
      label  = LABEL,
      options = {
        command = { "/bin/sh", "-c", cmd },
        cwd     = cwd,
        -- "none" runs the command directly: no login shell, no startup files.
        shell = "none",
        -- The pane closes when the script exits, which is what happens when the
        -- user presses q / Ctrl+Q / Esc in the panel. A script that fails
        -- within a second leaves the pane open so the error stays readable.
        exit    = { on_completion = true, quick_exit_threshold_ms = 1000 },
      },
    },
  }
  if not res then
    return { status = "error", error = tostring(err) }
  end

  local block_id = res.block_id
  if not block_id and type(res.block_ids) == "table" then
    block_id = res.block_ids[1]
  end
  S.block_id, S.session_id = block_id, session_id

  return {
    status   = "opened",
    block_id = block_id,
    cwd      = cwd,
    anchor   = anchor,
  }
end

local function toggle_panel(ctx, args)
  if alive(S.block_id) then return close_panel() end
  local existing = find_panel(ctx and ctx.session_id or S.session_id)
  if existing then
    S.block_id = existing
    S.session_id = ctx and ctx.session_id or S.session_id
    return close_panel()
  end
  return open_panel(ctx, args)
end

-- Actions ------------------------------------------------------------------

local function action(name, title, description, fn)
  rex.action{
    name = name,
    title = title,
    description = description,
    run = function(ctx, args)
      args = args or {}
      return fn(ctx, args)
    end,
  }
end

local function setup_actions()
  action("pi_usage_panel", "Pi: Token Usage Panel",
         "Toggle the live token-usage panel next to the focused pane",
         function(ctx, args) return toggle_panel(ctx, args) end)

  action("pi_usage_open", "Pi: Open Token Usage Panel",
         "Open the live token-usage panel next to the focused pane",
         function(ctx, args) return open_panel(ctx, args) end)

  action("pi_usage_close", "Pi: Close Token Usage Panel",
         "Close the live token-usage panel",
         function() return close_panel() end)
end

-- Setup --------------------------------------------------------------------

function M.setup(opts)
  opts = opts or {}
  for k, v in pairs(opts) do
    M.opts[k] = v
  end

  rex.bind(M.opts.toggle_key, "pi_usage_panel")
  setup_actions()
  return M
end

return M
