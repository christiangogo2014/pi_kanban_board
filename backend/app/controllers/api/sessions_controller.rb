module Api
  class SessionsController < ApplicationController
    # Drag & drop: persist the card placement and notify open boards.
    # With target_board_id the card migrates to another board; session cards
    # also have their pi session JSONL physically relocated to the target
    # board's project folder so `pi -r` / `pi -c` list it under the new project.
    def move
      card = CardState.find_by!(board_id: params[:board_id], pi_id: params[:id])
      source_board = card.board
      target_board = params[:target_board_id].present? ? Board.find(params[:target_board_id]) : source_board
      # RecordNotFound (404) if the column does not belong to the target board.
      column = target_board.columns.find(params[:column_id])
      position = params[:position].present? ? params[:position].to_i : nil
      position ||= (column.card_states.maximum(:position) || -1) + 1
      previous_column = card.column
      old_position = card.position

      # Preconditions BEFORE the DB transaction: refusing a relocation after
      # the card has already moved would leave the card on the target board
      # while its session file stays behind.
      blocker = nil
      if target_board.id != source_board.id && card.session_record
        blocker = relocation_blocker!(card.session_record, target_board)
        case blocker
        when :target_exists
          return render_json_error(
            "a session file with the same name already exists in the target project",
            status: :unprocessable_entity)
        when :in_use
          return render_json_error(
            "this session was modified moments ago — it looks like pi is currently " \
            "using it. Close/resume it in pi first, then move the card.",
            status: :conflict)
        end
      end

      CardState.transaction do
        if previous_column == column
          # Same column: close the gap at the old slot, then open one at the
          # target (the drag index refers to the list without the dragged card).
          if old_position && position > old_position
            column.card_states.where("position > ? AND position <= ?", old_position, position)
                  .update_all("position = position - 1")
          elsif old_position && position < old_position
            column.card_states.where("position >= ? AND position < ?", position, old_position)
                  .update_all("position = position + 1")
          end
        else
          # Cross column: close the gap in the source, open one in the target.
          if old_position
            previous_column.card_states.where("position > ?", old_position)
                           .update_all("position = position - 1")
          end
          column.card_states.where("position >= ?", position)
                .update_all("position = position + 1")
        end
        card.update!(board: target_board, column: column, position: position)
        normalize_positions!(column)
        normalize_positions!(previous_column) if previous_column && previous_column != column
      end

      if target_board.id != source_board.id
        relocate_session_file!(card.session_record, target_board) if card.session_record
        notify_board(source_board.project_dir)
        notify_board(target_board.project_dir)
      else
        notify_board(source_board.project_dir)
      end
      head :no_content
    end

    def rescan
      SessionScanner.new.full_scan
      head :no_content
    end

    # Full conversation tree of one session, for the visual navigator.
    def conversation
      session = SessionRecord.find_by!(pi_id: params[:id])
      return render_json_error("session file missing", status: :not_found) unless File.exist?(session.file_path)

      parsed = ConversationParser.new(session.file_path).call
      render json: { pi_id: session.pi_id, name: session.name, model: session.model,
                     cost: session.cost.to_f, **parsed }
    end

    private

    # Preconditions for relocating a session file. Returns nil (safe to move),
    # :in_use, or :target_exists. The mtime guard is heuristic — pi does not
    # expose any "session in use" marker (no lock files, no registry) — but an
    # actively running pi session is being appended to continuously, so a very
    # recent modification is the best available signal. Moving a file out from
    # under a live pi process can split the session (pi may recreate the file
    # at the old path on the next append).
    IN_USE_THRESHOLD = 2.minutes

    def relocation_blocker!(session, target_board)
      source = Pathname.new(session.file_path)
      return nil unless File.exist?(source)
      return :in_use if File.mtime(source) > IN_USE_THRESHOLD.ago

      target_dir = SessionScanner.root / target_board.project_dir
      return nil if source.dirname == target_dir

      return :target_exists if File.exist?(target_dir / source.basename)

      nil
    end

    # Physically move the pi session JSONL into the target board's project
    # folder (same filename) so `pi -r` / `pi -c` list it under the new
    # project. Preconditions were checked in relocation_blocker! before the
    # DB transaction. Updating SessionRecord.file_path right after the rename
    # makes any late watcher "removed" event for the old path a no-op:
    # remove_file finds nothing by the old path and destroys nothing.
    def relocate_session_file!(session, target_board)
      source = Pathname.new(session.file_path)
      return unless File.exist?(source)

      target_dir = SessionScanner.root / target_board.project_dir
      return if source.dirname == target_dir

      target = target_dir / source.basename
      if File.exist?(target)
        Rails.logger.warn("[SessionsController] target file appeared after precheck: #{target}")
        return
      end

      File.rename(source, target)
      session.update!(file_path: target.to_s, project_dir: target_board.project_dir)
    end

    # Rewrite positions as 0..n-1 in the column's stored order (fallback:
    # board sort order) so drag indexes stay consistent.
    def normalize_positions!(column)
      column.card_states.order(:position, :id).each_with_index do |c, i|
        c.update_columns(position: i) unless c.position == i
      end
    end

    def notify_board(project_dir)
      ActionCable.server.broadcast("board:#{project_dir}", { "event" => "refresh" })
    end
  end
end
