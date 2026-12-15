require "rails_helper"

RSpec.describe BoardChannel, type: :channel do
  let(:project_dir) { "--Users-chr-conversa--" }
  let(:watcher) { SessionsWatcher.new }

  before do
    allow(SessionsWatcher).to receive(:instance).and_return(watcher)
    stub_connection
  end

  it "streams the project's board stream and marks the board open" do
    subscribe(project_dir: project_dir)

    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_from("board:#{project_dir}")
    expect(watcher.open_boards).to contain_exactly(project_dir)
  end

  it "marks the board closed on unsubscribe" do
    subscribe(project_dir: project_dir)
    expect(watcher.open_boards).to contain_exactly(project_dir)

    subscription.unsubscribe_from_channel

    expect(watcher.open_boards).to be_empty
  end

  describe ".instance" do
    it "returns a memoized process-wide watcher" do
      allow(SessionsWatcher).to receive(:instance).and_call_original

      expect(SessionsWatcher.instance).to equal(SessionsWatcher.instance)
    end
  end
end
