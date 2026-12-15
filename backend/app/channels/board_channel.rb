# Subscribed by the SPA: streams refresh notifications for one project's
# board. Frontend subscribes with the raw project dir, e.g.
# "--Users-chr-conversa--"; broadcasts target "board:<dir>".
class BoardChannel < ApplicationCable::Channel
  def subscribed
    stream_from("board:#{params[:project_dir]}")
    # Register the open board so the sessions watcher only scans while
    # someone is actually looking at it (and reconciles on first open).
    SessionsWatcher.instance.open_board(params[:project_dir])
  end

  # Runs for every channel when the socket closes (refresh, tab close,
  # crash), so board counts never leak.
  def unsubscribed
    SessionsWatcher.instance.close_board(params[:project_dir])
  end
end
