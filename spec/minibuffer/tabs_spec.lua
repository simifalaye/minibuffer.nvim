local assert = require("luassert")

describe("minibuffer across tabs", function()
  local child

  local function exec(code)
    return vim.rpcrequest(child, "nvim_exec_lua", code, {})
  end

  before_each(function()
    -- ui2 needs an attached UI. Keep its windows and autocmds out of the test runner.
    child = vim.fn.jobstart(
      { vim.v.progpath, "--embed", "-u", "NONE", "-i", "NONE", "-n" },
      { rpc = true }
    )
    vim.rpcrequest(child, "nvim_ui_attach", 80, 24, { rgb = true })
    exec([[
      vim.opt.rtp:prepend(vim.fn.getcwd())
      require("vim._core.ui2").enable({ enable = true, msg = { targets = "msg" } })
      require("minibuffer").initialize()
      vim.ui.select = require("minibuffer.builtin.ui_select")
    ]])
  end)

  after_each(function()
    vim.fn.jobstop(child)
  end)

  for _, height in ipairs({ 0, 1, 3 }) do
    it("preserves cmdheight=" .. height .. " in both tabs after cancel", function()
      exec("vim.o.cmdheight = " .. height)
      exec([[
        vim.ui.select({ "one", "two", "three", "four" }, {}, function() end)
      ]])
      assert.is_true(exec("return vim.o.cmdheight") > height)
      exec("vim.cmd.wincmd('p'); vim.cmd.tabnew()")
      assert.equal(height, exec("return vim.o.cmdheight"))
      exec("vim.cmd.tabprevious(); vim.cmd.wincmd('p')")
      vim.rpcrequest(child, "nvim_input", "<Esc>")
      assert.is_true(vim.wait(1000, function()
        return exec('return not require("minibuffer").is_active()')
      end))
      assert.equal(height, exec("return vim.o.cmdheight"))
      exec("vim.cmd.tabnext()")
      assert.equal(height, exec("return vim.o.cmdheight"))
    end)
  end
end)
