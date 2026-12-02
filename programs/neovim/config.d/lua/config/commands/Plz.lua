---@type config.CommandDef
return {
  action = function(params)
    require('config.herdr_agent').dispatch {
      name = 'Plz',
      params = params,
      materialize_buffer = true,
      whole_file_without_range = true,
      text = function(ref, args)
        return ('%s の編集依頼(このファイルを直接編集して): %s'):format(ref, args)
      end,
    }
  end,
  opts = {
    nargs = '+',
    range = true,
    bang = true,
    desc = 'Ask a herdr agent to edit the range or file (with diagnostics unless !)',
  },
}
