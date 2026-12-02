---@class config.HerdrTarget
---@field pane_id string
---@field agent_status string
---@field terminal_title_stripped string

---@class config.HerdrAgent : config.HerdrTarget
---@field workspace_id string
---@field tab_id string

---@class config.HerdrDispatch
---@field name string
---@field params config.CommandParams
---@field materialize_buffer boolean
---@field whole_file_without_range boolean
---@field text fun(ref: string, args: string): string

local M = {}

local MAX_DIAGNOSTICS = 5
local MAX_MESSAGE_LEN = 120
local SEVERITY_LABEL = { [vim.diagnostic.severity.ERROR] = 'ERROR', [vim.diagnostic.severity.WARN] = 'WARN' }

---`agent start` は準備完了後に戻る。
---@param name string
---@param on_ready fun(agent: config.HerdrTarget)
local function spawn_agent(name, on_ready)
  local function fail(what, r)
    vim.notify(('%s: %s failed: %s'):format(name, what, r.stderr ~= '' and r.stderr or r.stdout), vim.log.levels.ERROR)
  end
  vim.notify(name .. ': no agent in this workspace; starting claude...')
  vim.system(
    { 'herdr', 'pane', 'split', '--pane', vim.env.HERDR_PANE_ID, '--direction', 'right', '--no-focus', '--cwd', vim.fn.getcwd() },
    { text = true },
    function(split)
      vim.schedule(function()
        if split.code ~= 0 then
          return fail('pane split', split)
        end
        local pane = vim.json.decode(split.stdout).result.pane
        local pane_id = pane.pane_id
        vim.system(
          { 'herdr', 'agent', 'start', 'claude-' .. pane.terminal_id, '--kind', 'claude', '--pane', pane_id },
          { text = true },
          function(start)
            vim.schedule(function()
              if start.code ~= 0 then
                return fail('agent start (pane ' .. pane_id .. ' left open)', start)
              end
              on_ready { pane_id = pane_id, terminal_title_stripped = 'claude (new)', agent_status = 'idle' }
            end)
          end
        )
      end)
    end
  )
end

---@param name string
---@return config.HerdrAgent[]?
local function candidates(name)
  local own_pane = vim.env.HERDR_PANE_ID
  local workspace = vim.env.HERDR_WORKSPACE_ID
  if not own_pane or not workspace then
    vim.notify(name .. ': not running inside a herdr pane.', vim.log.levels.ERROR)
    return
  end
  local res = vim.system({ 'herdr', 'agent', 'list' }, { text = true }):wait()
  if res.code ~= 0 then
    vim.notify(name .. ': herdr agent list failed: ' .. (res.stderr or ''), vim.log.levels.ERROR)
    return
  end
  ---@type config.HerdrAgent[]
  local agents = vim
    .iter(vim.json.decode(res.stdout).result.agents)
    :filter(function(a) ---@param a config.HerdrAgent
      return a.workspace_id == workspace and a.pane_id ~= own_pane
    end)
    :totable()
  local same_tab = vim.iter(agents):filter(function(a) ---@param a config.HerdrAgent
    return a.tab_id == vim.env.HERDR_TAB_ID
  end):totable()
  return #same_tab > 0 and same_tab or agents
end

---@param name string
---@param materialize boolean
---@return string?
local function buffer_file(name, materialize)
  if vim.bo.buftype ~= '' then
    vim.notify(name .. ': current buffer is not a file.', vim.log.levels.ERROR)
    return
  end
  local path = vim.api.nvim_buf_get_name(0)
  if not materialize then
    if path == '' then
      vim.notify(name .. ': current buffer is not a file.', vim.log.levels.ERROR)
      return
    end
    if vim.bo.modified then
      vim.notify(name .. ': buffer has unsaved changes; the agent reads the file on disk.', vim.log.levels.WARN)
    end
    return path
  end
  if path == '' then
    local ext = vim.bo.filetype ~= '' and vim.bo.filetype or 'txt'
    path = vim.fs.joinpath(vim.fn.stdpath 'state', 'plz', ('%s.%s'):format(os.date '%Y%m%d-%H%M%S', ext))
    vim.api.nvim_buf_set_name(0, path)
  end
  local needs_disk_copy = vim.bo.modified or vim.uv.fs_stat(path) == nil
  if needs_disk_copy then
    vim.fn.mkdir(vim.fs.dirname(path), 'p')
    local ok, err = pcall(function()
      vim.cmd 'silent write'
    end)
    if not ok then
      vim.notify(name .. ': write failed: ' .. tostring(err), vim.log.levels.ERROR)
      return
    end
  end
  return path
end

---@param line1 integer
---@param line2 integer
---@return string
local function diagnostics_suffix(line1, line2)
  local diags = vim
    .iter(vim.diagnostic.get(0, { severity = { min = vim.diagnostic.severity.WARN } }))
    :filter(function(d) ---@param d vim.Diagnostic
      return d.lnum + 1 >= line1 and d.lnum + 1 <= line2
    end)
    :totable()
  table.sort(diags, function(a, b)
    if a.severity ~= b.severity then
      return a.severity < b.severity
    end
    return a.lnum < b.lnum
  end)
  local items = {}
  for i = 1, math.min(#diags, MAX_DIAGNOSTICS) do
    local d = diags[i]
    local msg = d.message:gsub('%s+', ' ')
    if #msg > MAX_MESSAGE_LEN then
      msg = msg:sub(1, MAX_MESSAGE_LEN) .. '…'
    end
    items[i] = ('L%d %s %s: %s'):format(d.lnum + 1, SEVERITY_LABEL[d.severity], d.source or '?', msg)
  end
  if #diags > MAX_DIAGNOSTICS then
    items[#items + 1] = ('(+%d more)'):format(#diags - MAX_DIAGNOSTICS)
  end
  return #items > 0 and (' [diag: %s]'):format(table.concat(items, '; ')) or ''
end

---@param d config.HerdrDispatch
function M.dispatch(d)
  local params = d.params
  local agents = candidates(d.name)
  if not agents then
    return
  end
  local path = buffer_file(d.name, d.materialize_buffer)
  if not path then
    return
  end

  local line1, line2 = params.line1, params.line2
  local ref
  if params.range == 0 and d.whole_file_without_range then
    line1, line2 = 1, vim.api.nvim_buf_line_count(0)
    ref = path
  else
    -- コードを埋め込まずパスで範囲を参照する。複数行の引数はエージェントのTUIが1行ずつ送信してしまうし、
    -- エージェント自身がファイルを読める。
    ref = ('%s:%s'):format(path, line1 == line2 and tostring(line1) or ('%d-%d'):format(line1, line2))
  end
  local text = d.text(ref, params.args)
  if not params.bang then
    text = text .. diagnostics_suffix(line1, line2)
  end

  ---@param agent? config.HerdrTarget
  local function send(agent)
    if not agent then
      return
    end
    vim.system({ 'herdr', 'agent', 'prompt', agent.pane_id, text }, { text = true }, function(r)
      vim.schedule(function()
        if r.code ~= 0 then
          vim.notify(d.name .. ': ' .. (r.stderr ~= '' and r.stderr or r.stdout), vim.log.levels.ERROR)
        else
          vim.notify(d.name .. ': sent to ' .. agent.terminal_title_stripped)
        end
      end)
    end)
  end

  if #agents == 0 then
    spawn_agent(d.name, send)
    return
  end
  if #agents == 1 then
    send(agents[1])
    return
  end
  vim.ui.select(agents, {
    prompt = d.name .. ': which agent?',
    format_item = function(a)
      return ('%s [%s] %s'):format(a.terminal_title_stripped, a.agent_status, a.pane_id)
    end,
  }, send)
end

return M
