import Config

config :logger, :default_formatter, format: "[$level] $message\n"
config :logger, level: if(config_env() == :test, do: :error, else: :info)
# A crashed connection must not write the packets it was reading to the journal.
config :logger, handle_otp_reports: true, handle_sasl_reports: false
