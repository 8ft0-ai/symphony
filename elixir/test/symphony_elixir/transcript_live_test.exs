defmodule SymphonyElixir.TranscriptLiveTest do
  use SymphonyElixir.TestSupport

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias SymphonyElixir.TranscriptStore

  @endpoint SymphonyElixirWeb.Endpoint

  setup do
    previous_root = Application.get_env(:symphony_elixir, :transcripts_root)
    previous_enabled = Application.get_env(:symphony_elixir, :transcripts_enabled)
    endpoint_config = Application.get_env(:symphony_elixir, SymphonyElixirWeb.Endpoint, [])
    root = temp_path("symphony-transcript-live")

    Application.put_env(:symphony_elixir, :transcripts_root, root)
    Application.put_env(:symphony_elixir, :transcripts_enabled, true)

    Application.put_env(
      :symphony_elixir,
      SymphonyElixirWeb.Endpoint,
      Keyword.merge(endpoint_config,
        server: false,
        secret_key_base: String.duplicate("s", 64)
      )
    )

    start_supervised!({SymphonyElixirWeb.Endpoint, []})

    on_exit(fn ->
      restore_application_env(:transcripts_root, previous_root)
      restore_application_env(:transcripts_enabled, previous_enabled)
      Application.put_env(:symphony_elixir, SymphonyElixirWeb.Endpoint, endpoint_config)
      File.rm_rf(root)
    end)

    :ok
  end

  test "issue transcript view links persisted sessions and recent events" do
    issue = transcript_issue()
    persist_session(issue, "session-701", ~U[2026-08-22 04:00:00Z])

    assert {:ok, _view, html} = live(build_conn(), "/issues/#{issue.identifier}")
    assert html =~ issue.identifier
    assert html =~ "session-701"
    assert html =~ "Persisted Codex sessions"
    assert html =~ "/sessions/session-701"
    assert html =~ "turn_completed"
  end

  test "session transcript view exposes event details and API links" do
    issue = transcript_issue()
    persist_session(issue, "session-702", ~U[2026-08-22 05:00:00Z])

    assert {:ok, _view, html} = live(build_conn(), "/sessions/session-702")
    assert html =~ "session-702"
    assert html =~ issue.identifier
    assert html =~ "Session events"
    assert html =~ "/api/v1/sessions/session-702"
    assert html =~ "/api/v1/sessions/session-702/ndjson"
    assert html =~ "turn/completed"
    assert html =~ "Raw payload"
  end

  test "missing transcript resources render stable unavailable state" do
    assert {:ok, _view, issue_html} = live(build_conn(), "/issues/GH-999")
    assert issue_html =~ "Transcript unavailable"
    assert issue_html =~ "transcript_not_found"

    assert {:ok, _view, session_html} = live(build_conn(), "/sessions/missing-session")
    assert session_html =~ "Transcript unavailable"
    assert session_html =~ "session_not_found"
  end

  defp persist_session(issue, session_id, started_at) do
    context = %{
      workspace_path: "/tmp/#{session_id}",
      worker_host: "worker-ui",
      session_id: session_id,
      thread_id: "thread-#{session_id}",
      turn_id: "turn-1"
    }

    assert :ok =
             TranscriptStore.append(issue, context, %{
               event: :session_started,
               session_id: session_id,
               thread_id: context.thread_id,
               turn_id: context.turn_id,
               timestamp: started_at
             })

    assert :ok =
             TranscriptStore.append(issue, context, %{
               event: :turn_completed,
               payload: %{"method" => "turn/completed", "result" => %{"status" => "ok"}},
               timestamp: DateTime.add(started_at, 1, :second)
             })
  end

  defp transcript_issue do
    %Issue{
      id: "issue-transcript-live",
      identifier: "GH-701",
      title: "Inspect transcript UI",
      state: "In Progress"
    }
  end

  defp restore_application_env(key, nil), do: Application.delete_env(:symphony_elixir, key)
  defp restore_application_env(key, value), do: Application.put_env(:symphony_elixir, key, value)

  defp temp_path(prefix) do
    Path.join(System.tmp_dir!(), "#{prefix}-#{System.unique_integer([:positive])}")
  end
end
