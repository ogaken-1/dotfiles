---@type config.CommandDef
return {
  action = function(params)
    require('config.herdr_agent').dispatch {
      name = 'Ask',
      params = params,
      materialize_buffer = false,
      whole_file_without_range = false,
      text = function(ref, args)
        return ('%s について: %s'):format(ref, args)
      end,
    }
  end,
  opts = {
    nargs = '+',
    range = true,
    bang = true,
    desc = 'Send a question about the range (with its diagnostics unless !) to a herdr agent in this workspace',
  },
}
