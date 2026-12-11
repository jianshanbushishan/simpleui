local M = {}

local uv = vim.uv
local state = {
  is_updating = false,
  pending_update = false,
  active_job = nil,
  session_timer = nil,
}

local function safe_close(handle)
  if handle ~= nil and not handle:is_closing() then
    pcall(handle.stop, handle)
    handle:close()
  end
end

local function redraw_status()
  vim.cmd("redrawstatus")
end

local function parse_branch_header(header)
  if not header or not header:match("^## ") then
    return nil
  end

  local branch = header:match("^## No commits yet on (.+)$") or header:match("^## Initial commit on (.+)$")
  if branch then
    return vim.trim(branch)
  end

  if header:match("^## HEAD %(") then
    return "HEAD"
  end

  branch = header:match("^## (.-)%.%.%.") or header:match("^## (.+)$")
  return branch and vim.trim(branch) or nil
end

local function parse_status_output(output)
  local info = { modified = 0, added = 0, deleted = 0 }
  local lines = vim.split(output or "", "\n", { trimempty = true })

  for index, line in ipairs(lines) do
    if index == 1 and line:sub(1, 3) == "## " then
      info.branch = parse_branch_header(line)
    else
      local index_status = line:sub(1, 1)
      local worktree_status = line:sub(2, 2)
      local result = line:sub(1, 2)

      if result == "??" or index_status == "A" or worktree_status == "A" then
        info.added = info.added + 1
      end
      if index_status == "M" or worktree_status == "M" then
        info.modified = info.modified + 1
      end
      if index_status == "D" or worktree_status == "D" then
        info.deleted = info.deleted + 1
      end
    end
  end

  return info
end

local trigger_update

local function finish_update(info)
  vim.g.git_status_info = info
  state.is_updating = false
  state.active_job = nil
  redraw_status()

  if state.pending_update then
    state.pending_update = false
    trigger_update()
  end
end

trigger_update = function()
  if state.is_updating then
    state.pending_update = true
    return
  end

  state.is_updating = true
  local ok, job = pcall(vim.system, { "git", "status", "--porcelain=v1", "--branch", "--no-renames" }, {
    text = true,
    cwd = vim.fn.getcwd(),
  }, function(result)
    vim.schedule(function()
      if result.code ~= 0 or result.signal ~= 0 then
        finish_update(nil)
        return
      end

      finish_update(parse_status_output(result.stdout))
    end)
  end)

  if not ok then
    finish_update(nil)
    return
  end

  state.active_job = job
end

function M.refresh()
  trigger_update()
end

local function cleanup()
  state.pending_update = false
  if state.session_timer ~= nil then
    safe_close(state.session_timer)
    state.session_timer = nil
  end
  if state.active_job ~= nil then
    pcall(state.active_job.kill, state.active_job, 15)
    state.active_job = nil
  end
end

function M.start(opts)
  local settings = opts or {
    refresh_events = { "BufWritePost", "DirChanged" },
    session_load_delay = 100,
  }
  local group = vim.api.nvim_create_augroup("SimpleUiGitStatus", { clear = true })

  vim.api.nvim_create_autocmd(settings.refresh_events, {
    pattern = "*",
    group = group,
    callback = trigger_update,
  })

  vim.api.nvim_create_autocmd("SessionLoadPost", {
    pattern = "*",
    group = group,
    callback = function()
      if state.session_timer ~= nil then
        safe_close(state.session_timer)
        state.session_timer = nil
      end

      local timer = uv.new_timer()
      if timer == nil then
        trigger_update()
        return
      end

      state.session_timer = timer
      timer:start(settings.session_load_delay, 0, function()
        safe_close(timer)
        if state.session_timer == timer then
          state.session_timer = nil
        end
        vim.schedule(trigger_update)
      end)
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = cleanup,
  })

  trigger_update()
end

vim.g.git_status_info = nil

return M
