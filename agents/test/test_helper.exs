Code.require_file("fakes.exs", __DIR__)
Code.require_file("hunting/recording.exs", __DIR__)
# The sandbox of the routines is JavaScript: what needs it runs where somebody says where it is.
# The recorded hunts are on the real map, which is not in the public repository.
sandbox = if System.get_env("ROUTINES_RUNNER"), do: [], else: [:sandbox]
recording = if File.exists?(Agents.Hunting.Recording.path()), do: [], else: [:recording]
ExUnit.start(exclude: sandbox ++ recording)
# After it: this one is a case, too.
Code.require_file("mcp/helper.exs", __DIR__)
