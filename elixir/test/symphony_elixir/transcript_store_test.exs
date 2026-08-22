defmodule SymphonyElixir.TranscriptStoreTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.TranscriptStore

  @transcript_env_keys [
    :transcripts_enabled,
    :transcripts_root,
    :transcript_recent_events_limit,
    :log_file
  ]

  setup do
    previous = Map.new(@transcript_env_keys, &{&1, Application.get_env(:symphony_elixir, &1)})

    Enum.each(@transcript_env_keys, &Application.delete_env(:symphony_elixir, &1))

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> Application.delete_env(:symphony_elixir, key)
        {key, value} -> Application.put_env(:symphony_elixir, key, value)
      end)
    end)

    :ok
  end

  test "stores transcripts beside the configured Symphony log by default" do
    logs_root = temp_path("symphony-transcript-default-root")
    log_file = Path.join(logs_root, "log/symphony.log")
    Application.put_env(:symphony_elixir, :log_file, log_file)

    expected_root = Path.join(logs_root, "log/codex_sessions")

    assert TranscriptStore.default_root() == expected_root
    assert TranscriptStore.root() == expected_root

    assert TranscriptStore.issue_directory("GH/401") ==
             Path.join(expected_root, "issues/GH_401")

    assert TranscriptStore.manifest_path("GH/401") ==
             Path.join(expected_root, "issues/GH_401/manifest.json")

    assert TranscriptStore.relative_session_path("GH/401", %{"file_name" => "thread-1.ndjson"}) ==
             "issues/GH_401/thread-1.ndjson"
  end

  test "persists NDJSON events and a durable per-issue manifest" do
    transcripts_root = temp_path("symphony-transcript-append")
    Application.put_env(:symphony_elixir, :transcripts_root, transcripts_root)

    issue = %Issue{
      id: "issue-transcript-1",
      identifier: "GH-501",
      title: "Persist transcript",
      state: "In Progress"
    }

    context = %{
      workspace_path: "/tmp/transcript-workspace",
      worker_host: "worker-a",
      session_id: "thread-501-turn-1",
      thread_id: "thread-501",
      turn_id: "turn-1"
    }

    started_at = ~U[2026-08-22 01:02:03.123456Z]

    try do
      assert :ok =
               TranscriptStore.append(issue, context, %{
                 event: :session_started,
                 session_id: context.session_id,
                 thread_id: context.thread_id,
                 turn_id: context.turn_id,
                 timestamp: started_at
               })

      assert :ok =
               TranscriptStore.append(issue, context, %{
                 event: :notification,
                 payload: %{
                   "method" => "item/agentMessage/delta",
                   "params" => %{"delta" => "wrote tests"}
                 },
                 timestamp: DateTime.add(started_at, 1, :second)
               })

      assert :ok =
               TranscriptStore.append(issue, context, %{
                 event: :turn_completed,
                 payload: %{"method" => "turn/completed"},
                 timestamp: DateTime.add(started_at, 2, :second)
               })

      manifest = TranscriptStore.manifest_path(issue.identifier) |> File.read!() |> Jason.decode!()
      expected_session_id = context.session_id
      assert manifest["issue_id"] == issue.id
      assert manifest["issue_identifier"] == issue.identifier
      assert [%{"session_id" => ^expected_session_id} = session] = manifest["sessions"]
      assert session["status"] == "completed"
      assert session["event_count"] == 3
      assert session["worker_host"] == "worker-a"
      assert session["workspace_path"] == context.workspace_path
      assert session["last_event"] == "turn_completed"
      assert session["last_method"] == "turn/completed"

      lines =
        TranscriptStore.session_path(issue.identifier, session)
        |> File.read!()
        |> String.split("\n", trim: true)

      assert length(lines) == 3
      [first, second, third] = Enum.map(lines, &Jason.decode!/1)
      assert first["sequence"] == 1
      assert first["event"] == "session_started"
      assert first["ts"] == "2026-08-22T01:02:03.123456Z"
      assert second["method"] == "item/agentMessage/delta"
      assert second["data"]["payload"]["params"]["delta"] == "wrote tests"
      assert third["event"] == "turn_completed"
    after
      File.rm_rf(transcripts_root)
    end
  end

  test "accepts ISO8601 timestamps and supports paginated session reads" do
    transcripts_root = temp_path("symphony-transcript-pagination")
    Application.put_env(:symphony_elixir, :transcripts_root, transcripts_root)
    Application.put_env(:symphony_elixir, :transcript_recent_events_limit, 2)

    issue = %Issue{
      id: "issue-transcript-2",
      identifier: "GH-502",
      title: "Paginate transcript",
      state: "In Progress"
    }

    context = %{
      workspace_path: "/tmp/transcript-pagination",
      worker_host: nil,
      session_id: "thread-502-turn-1",
      thread_id: "thread-502",
      turn_id: "turn-1"
    }

    timestamps = [
      "2026-08-22T02:00:00.000000Z",
      "2026-08-22T02:00:01.000000Z",
      "2026-08-22T02:00:02.000000Z",
      "2026-08-22T02:00:03.000000Z"
    ]

    events = [
      %{
        event: :session_started,
        session_id: context.session_id,
        thread_id: context.thread_id,
        turn_id: context.turn_id
      },
      %{event: :notification, payload: %{"method" => "item/agentMessage/delta"}},
      %{event: :notification, payload: %{"method" => "thread/tokenUsage/updated"}},
      %{event: :turn_completed, payload: %{"method" => "turn/completed"}}
    ]

    try do
      events
      |> Enum.zip(timestamps)
      |> Enum.each(fn {event, timestamp} ->
        assert :ok = TranscriptStore.append(issue, context, Map.put(event, :timestamp, timestamp))
      end)

      assert {:ok, first_page} =
               TranscriptStore.read_session_events(context.session_id, limit: 2, order: :asc)

      assert Enum.map(first_page.events, & &1["sequence"]) == [1, 2]
      assert first_page.page.has_more
      assert first_page.page.next_cursor == 2

      assert {:ok, second_page} =
               TranscriptStore.read_session_events(context.session_id,
                 limit: 2,
                 order: :asc,
                 cursor: first_page.page.next_cursor
               )

      assert Enum.map(second_page.events, & &1["sequence"]) == [3, 4]
      refute second_page.page.has_more

      assert {:ok, recent} = TranscriptStore.recent_events(issue.identifier)
      assert Enum.map(recent, & &1["sequence"]) == [4, 3]

      assert {:ok, ndjson} = TranscriptStore.read_session_ndjson(context.session_id)
      assert ndjson.issue_identifier == issue.identifier
      assert String.split(ndjson.content, "\n", trim: true) |> length() == 4
    after
      File.rm_rf(transcripts_root)
    end
  end

  test "disabled transcript persistence is a non-writing no-op" do
    transcripts_root = temp_path("symphony-transcript-disabled")
    Application.put_env(:symphony_elixir, :transcripts_root, transcripts_root)
    Application.put_env(:symphony_elixir, :transcripts_enabled, false)

    issue = %Issue{
      id: "issue-transcript-disabled",
      identifier: "GH-503",
      title: "Disabled transcript",
      state: "In Progress"
    }

    assert :ok =
             TranscriptStore.append(issue, %{workspace_path: "/tmp/disabled"}, %{
               event: :session_started,
               session_id: "thread-disabled-turn-1",
               timestamp: ~U[2026-08-22 03:00:00Z]
             })

    refute File.exists?(transcripts_root)
    assert {:ok, []} = TranscriptStore.list_issue_sessions(issue.identifier)
    assert {:ok, []} = TranscriptStore.recent_events(issue.identifier)
    assert {:error, :session_not_found} = TranscriptStore.get_session("thread-disabled-turn-1")

    assert {:ok, session_events} = TranscriptStore.read_session_events("thread-disabled-turn-1")
    assert session_events.events == []
    refute session_events.page.has_more

    assert {:ok, ndjson} = TranscriptStore.read_session_ndjson("thread-disabled-turn-1")
    assert ndjson.content == ""
  end

  defp temp_path(prefix) do
    Path.join(System.tmp_dir!(), "#{prefix}-#{System.unique_integer([:positive])}")
  end
end
