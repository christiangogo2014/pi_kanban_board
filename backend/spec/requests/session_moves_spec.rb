require "rails_helper"

RSpec.describe "Session moves API", type: :request do
  let!(:board) do
    Board.create!(name: "/Users/chr/conversa", project_dir: "--Users-chr-conversa--").tap(&:ensure_default_columns!)
  end
  let!(:other_board) do
    Board.create!(name: "/Users/chr/masventa", project_dir: "--Users-chr-masventa--").tap(&:ensure_default_columns!)
  end
  let(:grounding) { board.columns.find_by!(title: "Grounding") }
  let(:qa) { board.columns.find_by!(title: "QA") }
  let(:other_todo) { other_board.columns.find_by!(title: "ToDo") }

  def make_card(pi_id:, position: 0)
    SessionRecord.find_by(pi_id: pi_id) ||
      SessionRecord.create!(pi_id: pi_id, file_path: "/sessions/x/#{pi_id}.jsonl",
                            project_dir: board.project_dir,
                            created_at_session: 1.day.ago, updated_at_session: Time.current)
    CardState.create!(board: board, pi_id: pi_id, column: grounding, position: position)
  end

  describe "PATCH /api/boards/:board_id/sessions/:id/move" do
    it "moves a card to another column and broadcasts" do
      make_card(pi_id: "mv-1")
      expect(ActionCable.server).to receive(:broadcast)

      patch "/api/boards/#{board.id}/sessions/mv-1/move",
            params: { column_id: qa.id, position: 0 }, as: :json

      expect(response).to have_http_status(:no_content)
      card = CardState.find_by!(pi_id: "mv-1")
      expect(card.column_id).to eq(qa.id)
      expect(card.position).to eq(0)
    end

    it "normalizes positions in source and destination columns" do
      make_card(pi_id: "mv-a", position: 0)
      make_card(pi_id: "mv-b", position: 1)
      make_card(pi_id: "mv-c", position: 2)

      patch "/api/boards/#{board.id}/sessions/mv-a/move",
            params: { column_id: qa.id, position: 0 }, as: :json

      grounding_cards = CardState.where(column: grounding).order(:position)
      expect(grounding_cards.map(&:pi_id)).to eq(%w[mv-b mv-c])
      expect(grounding_cards.map(&:position)).to eq([0, 1])
    end

    it "returns 404 for an unknown card" do
      patch "/api/boards/#{board.id}/sessions/nope/move",
            params: { column_id: qa.id }, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 when the column does not belong to the target board" do
      make_card(pi_id: "mv-1")
      patch "/api/boards/#{board.id}/sessions/mv-1/move",
            params: { column_id: qa.id, target_board_id: other_board.id }, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "cross-board move (target_board_id)" do
    let(:sessions_root) { Pathname.new(Dir.mktmpdir("sessions_root")) }

    before do
      allow(SessionScanner).to receive(:root).and_return(sessions_root)
      Dir.mkdir(sessions_root / board.project_dir)
      Dir.mkdir(sessions_root / other_board.project_dir)
    end

    after { FileUtils.remove_entry(sessions_root) }

    it "moves the card to the target board and column, normalizing both boards" do
      make_card(pi_id: "xmv-1", position: 0)
      make_card(pi_id: "xmv-2", position: 1)
      other_board.card_states.create!(pi_id: "xmv-3", column: other_todo, position: 0)

      expect(ActionCable.server).to receive(:broadcast).twice

      patch "/api/boards/#{board.id}/sessions/xmv-1/move",
            params: { column_id: other_todo.id, position: 0, target_board_id: other_board.id },
            as: :json

      expect(response).to have_http_status(:no_content)
      card = CardState.find_by!(pi_id: "xmv-1")
      expect(card.board_id).to eq(other_board.id)
      expect(card.column_id).to eq(other_todo.id)
      expect(card.position).to eq(0)
      expect(board.card_states.where(column: grounding).order(:position).map(&:pi_id))
        .to eq(["xmv-2"])
      expect(other_todo.card_states.order(:position).map(&:pi_id)).to eq(%w[xmv-1 xmv-3])
    end

    it "physically relocates the session JSONL to the target project folder" do
      # pi resolves `pi -r` / `pi -c` via SessionManager.list(cwd): sessions are
      # found by the FOLDER the JSONL lives in (--<encoded-cwd>--/), so moving
      # the file moves the session in pi. The filename is preserved so
      # `pi --session <id>` keeps working.
      path = sessions_root / board.project_dir / "2026-01-01T00-00-00-000Z_rel-1.jsonl"
      File.write(path, "{}")
      File.utime(1.hour.ago.to_time, 1.hour.ago.to_time, path) # not "in use" (guard is mtime-based)
      session = SessionRecord.create!(pi_id: "rel-1", file_path: path.to_s,
                                      project_dir: board.project_dir,
                                      created_at_session: 1.day.ago, updated_at_session: Time.current)
      make_card(pi_id: "rel-1")

      patch "/api/boards/#{board.id}/sessions/rel-1/move",
            params: { column_id: other_todo.id, target_board_id: other_board.id }, as: :json

      expect(response).to have_http_status(:no_content)
      new_path = sessions_root / other_board.project_dir / "2026-01-01T00-00-00-000Z_rel-1.jsonl"
      expect(File.exist?(new_path)).to be(true)
      expect(File.exist?(path)).to be(false)
      session.reload
      expect(session.file_path).to eq(new_path.to_s)
      expect(session.project_dir).to eq(other_board.project_dir)
    end

    it "refuses to overwrite an existing session file at the target path" do
      path = sessions_root / board.project_dir / "f_rel-2.jsonl"
      File.write(path, "{}")
      File.utime(1.hour.ago.to_time, 1.hour.ago.to_time, path) # not "in use" (guard is mtime-based)
      session = SessionRecord.create!(pi_id: "rel-2", file_path: path.to_s,
                                      project_dir: board.project_dir,
                                      created_at_session: 1.day.ago, updated_at_session: Time.current)
      make_card(pi_id: "rel-2")
      File.write(sessions_root / other_board.project_dir / "f_rel-2.jsonl", "occupied")

      patch "/api/boards/#{board.id}/sessions/rel-2/move",
            params: { column_id: other_todo.id, target_board_id: other_board.id }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(File.exist?(path)).to be(true)
      expect(File.read(sessions_root / other_board.project_dir / "f_rel-2.jsonl")).to eq("occupied")
    end

    it "refuses to move a session that looks actively in use by pi" do
      # pi exposes no "session open" marker, so the guard is heuristic: an
      # actively running pi session is appended to continuously, hence a very
      # recent file mtime means the session is live and renaming it could
      # split it (pi may recreate the file at the old path on next append).
      path = sessions_root / board.project_dir / "live_rel-3.jsonl"
      File.write(path, "{}")
      SessionRecord.create!(pi_id: "rel-3", file_path: path.to_s,
                            project_dir: board.project_dir,
                            created_at_session: 1.day.ago, updated_at_session: Time.current)
      make_card(pi_id: "rel-3")

      patch "/api/boards/#{board.id}/sessions/rel-3/move",
            params: { column_id: other_todo.id, target_board_id: other_board.id }, as: :json

      expect(response).to have_http_status(:conflict)
      expect(File.exist?(path)).to be(true)
      expect(File.exist?(sessions_root / other_board.project_dir / "live_rel-3.jsonl")).to be(false)
      expect(CardState.find_by!(pi_id: "rel-3").board_id).to eq(board.id)
    end

    it "supports a same-board bulk move (target_board_id = source) without relocating files" do
      make_card(pi_id: "sb-1", position: 0)
      make_card(pi_id: "sb-2", position: 1)
      session = CardState.find_by!(pi_id: "sb-1").session_record
      old_path = session.file_path

      expect(ActionCable.server).to receive(:broadcast).once

      patch "/api/boards/#{board.id}/sessions/sb-1/move",
            params: { column_id: qa.id, position: 0, target_board_id: board.id },
            as: :json

      expect(response).to have_http_status(:no_content)
      card = CardState.find_by!(pi_id: "sb-1")
      expect(card.board_id).to eq(board.id)
      expect(card.column_id).to eq(qa.id)
      # Session file and record are untouched on same-board moves
      expect(session.reload.file_path).to eq(old_path)
      expect(session.reload.project_dir).to eq(board.project_dir)
    end

    it "moves a manual task card without touching any session file" do
      CardState.create!(board: board, pi_id: "manual-abc", kind: "manual",
                        title: "Ship it", column: grounding, position: 0)

      patch "/api/boards/#{board.id}/sessions/manual-abc/move",
            params: { column_id: other_todo.id, target_board_id: other_board.id }, as: :json

      expect(response).to have_http_status(:no_content)
      expect(CardState.find_by!(pi_id: "manual-abc").board_id).to eq(other_board.id)
      expect(SessionRecord.where(pi_id: "manual-abc")).to be_empty
    end

    it "does not re-create a duplicate card on the source board after rescan" do
      path = sessions_root / board.project_dir / "g_dup-1.jsonl"
      File.write(path, "{}")
      File.utime(1.hour.ago.to_time, 1.hour.ago.to_time, path) # not "in use" (guard is mtime-based)
      session = SessionRecord.create!(pi_id: "dup-1", file_path: path.to_s,
                                      project_dir: board.project_dir,
                                      created_at_session: 1.day.ago, updated_at_session: Time.current)
      make_card(pi_id: "dup-1")

      patch "/api/boards/#{board.id}/sessions/dup-1/move",
            params: { column_id: other_todo.id, target_board_id: other_board.id }, as: :json

      # The app moved the file too, so a rescan of the new path confirms the
      # placement on the target board and creates nothing on the source board.
      SessionScanner.new(sessions_root).upsert_file(
        (sessions_root / other_board.project_dir / "g_dup-1.jsonl").to_s)
      expect(CardState.where(pi_id: "dup-1").count).to eq(1)
      expect(CardState.find_by!(pi_id: "dup-1").board_id).to eq(other_board.id)
    end
  end
end
