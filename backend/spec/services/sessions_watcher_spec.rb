require "rails_helper"

RSpec.describe SessionsWatcher do
  let(:scanner) { instance_double(SessionScanner, root: "/sessions") }
  let(:watcher) { described_class.new(scanner: scanner) }
  let(:project_dir) { "--Users-chr-conversa--" }

  describe "#handle_changes" do
    let(:session) do
      SessionRecord.new(pi_id: "abc", project_dir: project_dir,
                        name: "Live card", file_path: "/sessions/x/y.jsonl")
    end
    let(:card_state) { CardState.new(pi_id: "abc") }

    before do
      allow(ActionCable.server).to receive(:broadcast)
    end

    it "upserts added files and refreshes the board stream" do
      allow(scanner).to receive(:upsert_file)
        .with("/sessions/new.jsonl")
        .and_return({ session: session, card_state: card_state })

      watcher.send(:handle_changes, [], ["/sessions/new.jsonl"], [])

      expect(ActionCable.server).to have_received(:broadcast)
        .with("board:#{project_dir}", hash_including("event" => "refresh"))
    end

    it "removes deleted files and refreshes the board stream" do
      allow(scanner).to receive(:upsert_file).and_return(nil)
      allow(scanner).to receive(:remove_file)
        .with("/sessions/gone.jsonl")
        .and_return({ removed: "xyz", pi_id: "xyz", project_dir: project_dir })

      watcher.send(:handle_changes, [], [], ["/sessions/gone.jsonl"])

      expect(ActionCable.server).to have_received(:broadcast)
        .with("board:#{project_dir}", hash_including("event" => "refresh"))
    end

    it "ignores files the parser cannot read" do
      allow(scanner).to receive(:upsert_file).and_return(nil)
      allow(scanner).to receive(:remove_file).and_return(nil)

      watcher.send(:handle_changes, ["/sessions/broken.jsonl"], [], [])

      expect(ActionCable.server).not_to have_received(:broadcast)
    end

    it "deduplicates refreshes for multiple changes in one project" do
      allow(scanner).to receive(:upsert_file).and_return(
        { session: session, card_state: card_state })

      watcher.send(:handle_changes, [], ["/sessions/a.jsonl", "/sessions/b.jsonl"], [])

      expect(ActionCable.server).to have_received(:broadcast)
        .with("board:#{project_dir}", hash_including("event" => "refresh")).once
    end
  end

  # Demand-gated scanning: one cheap tick per interval while at least one
  # board is open, parked (no I/O) otherwise. First open reconciles the
  # whole tree; subsequent ticks diff a {path => [mtime, size]} snapshot.
  describe "demand-gated scanning" do
    let(:root) { Pathname.new(Dir.mktmpdir("sessions-watcher-spec")) }
    let(:scanner) { instance_double(SessionScanner, root: root) }
    let(:watcher) { described_class.new(scanner: scanner) }

    before do
      allow(ActionCable.server).to receive(:broadcast)
      allow(scanner).to receive(:full_scan)
      watcher.open_board(project_dir)
    end

    after { FileUtils.remove_entry(root) if File.directory?(root) }

    def write_session(name)
      path = root + project_dir + name
      FileUtils.mkdir_p(path.dirname)
      File.write(path, "x")
      path
    end

    it "is parked while no board is open" do
      parked = described_class.new(scanner: scanner)

      expect(parked.tick).to be(false)
      expect(scanner).not_to have_received(:full_scan)
    end

    it "reconciles on the first tick after a board opens" do
      watcher.tick

      expect(scanner).to have_received(:full_scan)
      expect(ActionCable.server).to have_received(:broadcast)
        .with("board:#{project_dir}", hash_including("event" => "refresh"))
    end

    it "routes added, modified and removed files on the next tick" do
      kept     = write_session("kept.jsonl")
      modified = write_session("modified.jsonl")
      gone     = write_session("gone.jsonl")
      watcher.tick # first tick seeds the snapshot

      File.write(modified, "y" * 42)
      added = write_session("added.jsonl")
      File.delete(gone)

      allow(scanner).to receive(:upsert_file).and_return(nil)
      allow(scanner).to receive(:remove_file).and_return(nil)
      watcher.tick

      expect(scanner).to have_received(:upsert_file).with(modified.to_s)
      expect(scanner).to have_received(:upsert_file).with(added.to_s)
      expect(scanner).to have_received(:remove_file).with(gone.to_s)
      expect(scanner).not_to have_received(:upsert_file).with(kept.to_s)
    end

    it "does not rescan unchanged files on a quiet tick" do
      write_session("quiet.jsonl")
      watcher.tick
      allow(scanner).to receive(:upsert_file).and_return(nil)

      watcher.tick

      expect(scanner).not_to have_received(:upsert_file)
    end

    it "parks again once the last board closes, and wakes on reopen" do
      watcher.close_board(project_dir)
      expect(watcher.tick).to be(false)
      expect(scanner).not_to have_received(:full_scan)

      watcher.open_board(project_dir)
      expect(watcher.tick).to be(true)
      expect(scanner).to have_received(:full_scan)
    end
  end
end
