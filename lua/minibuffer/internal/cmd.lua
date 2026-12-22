local config = require("minibuffer.config")
local state = require("minibuffer.internal.state")
local util = require("minibuffer.internal.util")

local M = {}

---@alias minibuffer.internal.cmd.PopupItem any[]
---@alias minibuffer.internal.cmd.PopupItems minibuffer.internal.cmd.PopupItem[]

---@class minibuffer.internal.cmd.State
---@field is_active boolean
---@field buf integer? Completion display buffer.
---@field win integer? Completion display window.
---@field mark integer? Selection extmark.
---@field items minibuffer.internal.cmd.PopupItems
---@field selected integer Zero-based selected completion index, or -1 when nothing is selected.
---@field first_visible integer Zero-based index of the first visible item.
---@field commands table<string, vim.api.keyset.command_info> Command info
---@field cmdheight integer The value that cmdheight should currently be set to

---@type minibuffer.internal.cmd.State
local s = {
  -- internal
  is_pending = false,
  is_active = false,
  buf = nil,
  win = nil,
  mark = nil,
  items = {},
  selected = -1,
  first_visible = 0,
  commands = {},
  cmdheight = vim.o.cmdheight,
}

---@return boolean
local function valid_buf()
  return s.buf ~= nil and vim.api.nvim_buf_is_valid(s.buf)
end

---@return boolean
local function valid_win()
  return s.win ~= nil and vim.api.nvim_win_is_valid(s.win)
end

---Set the completion display height and corresponding command-line height.
---@param height integer Completion display height.
---@return nil
local function set_height(height)
  if not valid_win() then
    return
  end

  local dynamic_height = config.cmd.dynamic_height == true
  if config.cmd.autotrigger and not dynamic_height then
    local prev_display_height = vim.api.nvim_win_get_height(s.win)
    height = math.max(prev_display_height, height)
  end

  s.cmdheight = height + 1
  util.set_win_height(s.win, height)
  util.set_cmdheight(state.win_states, config.dynamic_window_resize, s.cmdheight)
end

---Add command descriptions to completion items.
---
---Only command-name completion is enriched. If the completion already
---contains an `info` field, it is left unchanged.
---@param items minibuffer.internal.cmd.PopupItems
---@return minibuffer.internal.cmd.PopupItems
local function enrich_items(items)
  if vim.fn.getcmdtype() ~= ":" then
    return items
  end

  local cmdline = vim.fn.getcmdline()

  -- Only enrich the initial command name. Once there is whitespace,
  -- we are completing an argument rather than the command itself.
  if cmdline:match("^%s*%S+%s") then
    return items
  end

  for _, item in ipairs(items) do
    local word = item[1]
    if word and word ~= "" and (item[4] == nil or item[4] == "") then
      local command = s.commands[word]
      if command then
        if command.definition and command.definition ~= "" then
          item[4] = command.definition
        ---@diagnostic disable-next-line: undefined-field
        elseif command.desc and command.desc ~= "" then
          ---@diagnostic disable-next-line: undefined-field
          item[4] = command.desc
        end
      end
    end
  end

  return items
end

---Format a single completion item for display.
---@param item minibuffer.internal.cmd.PopupItem
---@return table[] Highlighted line data.
local function format_item(item)
  local word = item[1] or ""
  local menu = item[3] or ""
  local info = item[4] or ""

  local line = {
    {
      text = " " .. word,
      hl = "Normal",
    },
  }
  if menu ~= "" then
    line[#line + 1] = {
      text = " - " .. menu,
      hl = "Comment",
    }
  elseif info ~= "" then
    line[#line + 1] = {
      text = " - " .. info,
      hl = "Comment",
    }
  end

  return line
end

---Render the current completion popup.
---@return nil
local function render()
  if not s.is_active or not valid_win() or not valid_buf() then
    return
  end

  local count = #s.items
  if count == 0 then
    s.first_visible = 0
    s.mark = nil

    vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, {})
    vim.api.nvim_buf_clear_namespace(s.buf, state.ns, 0, -1)

    set_height(0)
    return
  end

  local max_height = config.cmd.max_height or 15
  local height = math.min(max_height, count)

  set_height(height)

  -- Keep the selected item within the visible range
  if s.selected >= 0 and s.selected < count then
    if s.selected < s.first_visible then
      s.first_visible = s.selected
    elseif s.selected >= s.first_visible + height then
      s.first_visible = s.selected - height + 1
    end
  end

  -- Clamp the scroll position when the list changes
  s.first_visible = math.max(0, math.min(s.first_visible, math.max(0, count - height)))

  local last_visible = math.min(s.first_visible + height, count)
  local lines = {}

  -- first_visible and selected are zero-based, lua arrays are one-based
  for i = s.first_visible + 1, last_visible do
    lines[#lines + 1] = format_item(s.items[i])
  end

  util.write_highlighted_lines(s.buf, state.ns, lines)

  -- Recreate the selection highlight at its row in the visible slice
  if s.mark then
    pcall(vim.api.nvim_buf_del_extmark, s.buf, state.ns, s.mark)
    s.mark = nil
  end
  if s.selected >= s.first_visible and s.selected < last_visible then
    s.mark = vim.api.nvim_buf_set_extmark(
      s.buf,
      state.ns,
      s.selected - s.first_visible,
      0,
      { line_hl_group = "MinibufferSelection" }
    )
  end

  vim.api.nvim__redraw({ flush = true, cursor = true })
end

---Handle a `vim.ui_attach()` event.
---@param event string UI event name.
---@param ... any Event-specific arguments.
---@return nil
local function on_event(event, ...)
  if not s.is_active then
    return
  end

  if event == "popupmenu_show" then
    -- Without "noselect", retriggering would insert a match on every change
    state.cmd_triggered = vim.o.wildmode:find("noselect") ~= nil
    local items, selected = ...

    s.items = enrich_items(items)
    s.selected = selected
    s.first_visible = 0
    render()
  elseif event == "popupmenu_select" then
    s.selected = ...

    if not valid_buf() then
      return
    end
    render()
  elseif event == "popupmenu_hide" then
    s.items = {}
    s.selected = -1
    s.first_visible = 0
    render()
  end
end

---Create the completion display window.
---@return boolean success Whether the window was created.
local function create_window()
  local cmd_win = util.get_cmd_win()
  if not cmd_win then
    return false
  end

  s.buf = vim.api.nvim_create_buf(false, true)

  s.win = vim.api.nvim_open_win(s.buf, false, {
    relative = "editor",
    width = vim.o.columns,
    height = 1,
    row = vim.o.lines - 1,
    col = 0,
    style = "minimal",
    border = "none",
    hide = true,
    zindex = vim.api.nvim_win_get_config(cmd_win).zindex + 1,
  })

  vim.api.nvim_win_call(s.win, function()
    vim.api.nvim_set_option_value("filetype", "", { scope = "local" })
    vim.api.nvim_set_option_value("eventignorewin", "all", { scope = "local" })
    vim.api.nvim_set_option_value("wrap", false, { scope = "local" })
    vim.api.nvim_set_option_value("linebreak", false, { scope = "local" })
    vim.api.nvim_set_option_value("swapfile", false, { scope = "local" })
    vim.api.nvim_set_option_value("modifiable", true, { scope = "local" })
    vim.api.nvim_set_option_value("bufhidden", "hide", { scope = "local" })
    vim.api.nvim_set_option_value("buftype", "nofile", { scope = "local" })
    vim.api.nvim_set_option_value(
      "winhighlight",
      "Normal:MinibufferNormal,NormalFloat:MinibufferNormal,EndOfBuffer:MinibufferNormal",
      { scope = "local" }
    )
  end)

  return true
end

---Enable the custom command-line completion popup.
---@return nil
function M.enable()
  if not config.cmd.enabled then
    return
  end

  if s.is_pending or s.is_active then
    return
  end

  s.is_pending = true
  state.win_states = util.get_window_states()
  s.commands = vim.api.nvim_get_commands({ builtin = false }) -- TODO: use true when implemented

  vim.schedule(function()
    if not s.is_pending then
      return
    end
    s.is_pending = false

    if vim.fn.mode() ~= "c" then
      return
    end

    if not create_window() then
      return
    end

    s.is_active = true

    vim.ui_attach(state.ns, {
      ext_popupmenu = true,
    }, on_event)

    if config.cmd.autotrigger then
      -- Start completion immediately
      vim.fn.wildtrigger()

      -- Setup keymaps and autocmds for autotrigger support
      vim.keymap.set("c", "<C-y>", function()
        if vim.fn.wildmenumode() == 0 then
          return "<C-y>"
        end

        -- Accept the current completion and immediately trigger the next one
        vim.api.nvim_feedkeys(vim.keycode("<C-y>"), "n", false)
        vim.schedule(function()
          if s.is_active and vim.fn.mode() == "c" then
            vim.fn.wildtrigger()
          end
        end)

        return ""
      end, {
        expr = true,
        nowait = true,
        silent = true,
        noremap = true,
      })
    end
  end)
end

---Disable the custom command-line completion popup.
---@return nil
function M.disable()
  s.is_pending = false
  state.cmd_triggered = false

  if not s.is_active then
    return
  end

  s.is_active = false

  vim.ui_detach(state.ns)

  local _, _ = pcall(vim.keymap.del, "c", "<C-y>")

  util.set_cmdheight(state.win_states, config.dynamic_window_resize)

  -- Cleanup window and buf
  if valid_win() then
    local _, _ = pcall(vim.api.nvim_win_close, s.win, true)
  end
  if valid_buf() then
    local _, _ = pcall(vim.api.nvim_buf_delete, s.buf, { force = true })
  end

  -- Reset state
  s.win = nil
  s.buf = nil
  s.mark = nil
  s.items = {}
  s.selected = -1
  s.first_visible = 0
  s.cmdheight = 0
end

---Check whether the custom completion popup is pending
---@return boolean
function M.is_pending()
  return s.is_pending
end

---Check whether the custom completion popup is active
---@return boolean
function M.is_active()
  return s.is_active
end

--- Set the cmdheight to internally stored value
function M.update_cmdheight()
  if not s.is_active then
    return
  end

  util.set_cmdheight(
    state.win_states,
    config.dynamic_window_resize,
    s.cmdheight > 0 and s.cmdheight or 1
  )
end

--- Cleanup old state and restore windows
function M.cleanup()
  if state.win_states then
    util.restore_window_states(state.win_states)
  end
  state.cleanup()
end

return M
