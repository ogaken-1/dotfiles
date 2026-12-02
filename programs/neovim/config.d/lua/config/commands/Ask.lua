---@class config.HerdrAgent
---@field pane_id string
---@field workspace_id string
---@field tab_id string
---@field agent_status string
---@field terminal_title_stripped string

local MAX_DIAGNOSTICS = 5
local MAX_MESSAGE_LEN = 120
local SEVERITY_LABEL = { [vim.diagnostic.severity.ERROR] = 'ERROR', [vim.diagnostic.severity.WARN] = 'WARN' }

---選択範囲への質問を、同じherdr workspaceで動いているagentに送る
---@type config.CommandDef
return {
  action = function(params)
    local own_pane = vim.env.HERDR_PANE_ID
    local workspace = vim.env.HERDR_WORKSPACE_ID
    if not own_pane or not workspace then
      vim.notify('Ask: not running inside a herdr pane.', vim.log.levels.ERROR)
      return
    end

    local path = vim.api.nvim_buf_get_name(0)
    if path == '' or vim.bo.buftype ~= '' then
      vim.notify('Ask: current buffer is not a file.', vim.log.levels.ERROR)
      return
    end

    local res = vim.system({ 'herdr', 'agent', 'list' }, { text = true }):wait()
    if res.code ~= 0 then
      vim.notify('Ask: herdr agent list failed: ' .. (res.stderr or ''), vim.log.levels.ERROR)
      return
    end
    ---@type config.HerdrAgent[]
    local agents = vim
      .iter(vim.json.decode(res.stdout).result.agents)
      :filter(function(a) ---@param a config.HerdrAgent
        return a.workspace_id == workspace and a.pane_id ~= own_pane
      end)
      :totable()
    if #agents == 0 then
      vim.notify('Ask: no agent in this workspace.', vim.log.levels.WARN)
      return
    end
    -- Prefer agents in the same tab: they are the ones the user is working beside.
    local same_tab = vim.iter(agents):filter(function(a) ---@param a config.HerdrAgent
      return a.tab_id == vim.env.HERDR_TAB_ID
    end):totable()
    if #same_tab > 0 then
      agents = same_tab
    end

    -- Reference the range by path instead of embedding the code: a multi-line argument would be submitted line by
    -- line by the agent TUI, and the agent can read the file itself.
    local range = params.line1 == params.line2 and tostring(params.line1) or ('%d-%d'):format(params.line1, params.line2)
    local text = ('%s:%s について: %s'):format(path, range, params.args)
    if not params.bang then
      local diags = vim
        .iter(vim.diagnostic.get(0, { severity = { min = vim.diagnostic.severity.WARN } }))
        :filter(function(d) ---@param d vim.Diagnostic
          return d.lnum + 1 >= params.line1 and d.lnum + 1 <= params.line2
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
      if #items > 0 then
        text = ('%s [diag: %s]'):format(text, table.concat(items, '; '))
      end
    end
    if vim.bo.modified then
      vim.notify('Ask: buffer has unsaved changes; the agent reads the file on disk.', vim.log.levels.WARN)
    end

    local function send(agent)
      if not agent then
        return
      end
      vim.system({ 'herdr', 'agent', 'prompt', agent.pane_id, text }, { text = true }, function(r)
        vim.schedule(function()
          if r.code ~= 0 then
            vim.notify('Ask: ' .. (r.stderr ~= '' and r.stderr or r.stdout), vim.log.levels.ERROR)
          else
            vim.notify('Ask: sent to ' .. agent.terminal_title_stripped)
          end
        end)
      end)
    end

    if #agents == 1 then
      send(agents[1])
      return
    end
    vim.ui.select(agents, {
      prompt = 'Ask which agent?',
      format_item = function(a)
        return ('%s [%s] %s'):format(a.terminal_title_stripped, a.agent_status, a.pane_id)
      end,
    }, send)
  end,
  opts = {
    nargs = '+',
    range = true,
    bang = true,
    desc = 'Send a question about the range (with its diagnostics unless !) to a herdr agent in this workspace',
  },
}
