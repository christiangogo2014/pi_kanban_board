# Demand-gated scanner for the mounted pi sessions tree. A single thread
# parks while no board is open (an in-memory flag check, zero I/O) and,
# while boards are open, runs one cheap pass per tick: a glob over
# <root>/*/*.jsonl plus one stat per file, diffed against an in-memory
# snapshot. On add/change → incremental upsert, on removal → record
# cleanup, all followed by a refresh broadcast so open boards update live.
#
# Replaces the `listen` gem in forced polling mode: Docker Desktop mounts
# (VirtioFS) emit no inotify events, and a forced full-tree poll at ~2s
# consumed constant CPU/IO whether or not anyone was looking. BoardChannel
# registers/unregisters open boards; the first tick after opening
# reconciles everything missed while parked (full_scan).
class SessionsWatcher
  # Scan cadence while boards are open; seconds. PARK_INTERVAL applies
  # while parked: an in-memory flag check at 1s granularity.
  INTERVAL = Float(ENV.fetch("WATCHER_INTERVAL", 5))
  PARK_INTERVAL = 1.0

  # Process-wide instance: shared by BoardChannel (open/close bookkeeping)
  # and the initializer (start). Plain memoization keeps the class
  # constructible, so tests can get a fresh registry per example.
  def self.instance
    @instance ||= new
  end

  def initialize(scanner: SessionScanner.new)
    @scanner = scanner
    @mutex = Mutex.new
    @open_boards = Hash.new(0) # project_dir => open subscription count
    @snapshot = nil            # { path => [mtime, size] } from the last tick
    @thread = nil
  end

  # Open-board registry: project_dir => open BoardChannel subscription
  # count. The scanner only runs while at least one board is open.
  def open_board(project_dir)
    @mutex.synchronize { @open_boards[project_dir] += 1 }
  end

  def close_board(project_dir)
    @mutex.synchronize { @open_boards[project_dir] -= 1 if @open_boards[project_dir] > 0 }
  end

  # Project dirs with at least one open subscription.
  def open_boards
    @mutex.synchronize { @open_boards.select { |_, count| count.positive? }.keys }
  end

  # Start the background scan thread. The thread parks immediately when no
  # board is open, so the idle cost is one flag check per second.
  def start
    return if @thread&.alive?

    @thread = Thread.new do
      loop { sleep(tick ? INTERVAL : PARK_INTERVAL) }
    end
    @thread.name = "sessions-watcher"
    Rails.logger.info("[SessionsWatcher] demand scanner started (interval #{INTERVAL}s)")
  end

  def stop
    @thread&.kill
    @thread = nil
  end

  # One scheduler iteration: scan if (and only if) boards are open. Returns
  # true when a scan ran; the start loop maps that to INTERVAL.
  def tick
    return false if open_boards.empty?

    scan_once
    true
  end

  private

  def scan_once
    current = snapshot_tree
    previous = @mutex.synchronize do
      prev = @snapshot
      @snapshot = current
      prev
    end

    if previous.nil?
      # First pass since boot (or first open): reconcile everything the
      # parked watcher missed, then refresh every open board.
      @scanner.full_scan
      open_boards.each { |dir| broadcast_refresh(dir) }
      return
    end

    added    = current.keys - previous.keys
    removed  = previous.keys - current.keys
    modified = (current.keys & previous.keys).select { |path| current[path] != previous[path] }

    return if added.empty? && removed.empty? && modified.empty?

    Rails.logger.info(
      "[SessionsWatcher] sessions changed: +#{added.size} ~#{modified.size} -#{removed.size}"
    )
    handle_changes(modified, added, removed)
  end

  # One pass over the tree: { path => [mtime, size] } for every .jsonl file.
  # Cheap by design: one glob + one stat per file, no recursion into
  # non-session files.
  def snapshot_tree
    Dir.glob(@scanner.root.join("*", "*.jsonl")).each_with_object({}) do |path, map|
      stat = begin
        File.stat(path)
      rescue StandardError
        next # file vanished between glob and stat
      end
      map[path] = [stat.mtime.to_i, stat.size]
    end
  end

  def handle_changes(modified, added, removed)
    changed_projects = []

    (added + modified).each do |path|
      begin
        result = @scanner.upsert_file(path)
      rescue StandardError => e
        Rails.logger.warn("[SessionsWatcher] upsert failed for #{path}: #{e.class}: #{e.message}")
        next
      end
      next unless result

      changed_projects << result[:session].project_dir
    end

    removed.each do |path|
      result = @scanner.remove_file(path)
      next unless result

      # Prefer the scanner's project_dir; fall back to the path (identical in
      # practice: a record's project_dir is its file's directory basename).
      changed_projects << (result[:project_dir] || File.basename(File.dirname(path)))
    end

    changed_projects.uniq.compact.each { |dir| broadcast_refresh(dir) }
  end

  # Notify all open boards for this project so the SPA refetches.
  def broadcast_refresh(project_dir)
    ActionCable.server.broadcast("board:#{project_dir}", { "event" => "refresh" })
  end
end
