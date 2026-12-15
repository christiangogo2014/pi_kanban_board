# Boot-time full scan, then start the demand-gated background watcher
# (it parks until a board is opened over ActionCable).
# Runs after initialization so models and Turbo are ready.
Rails.application.config.after_initialize do
  # Skip in tests: specs use their own tmp session roots, and a boot-time scan
  # of the real SESSIONS_ROOT (mounted into the test container) would pollute
  # the test database with hundreds of real sessions.
  next if Rails.env.test?
  next unless File.directory?(SessionScanner.new.root.to_s)

  begin
    SessionScanner.new.full_scan
    SessionsWatcher.instance.start
  rescue StandardError => e
    Rails.logger.warn("[SessionsWatcher] failed to start: #{e.class}: #{e.message}")
  end
end
