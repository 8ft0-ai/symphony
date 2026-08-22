defmodule SymphonyElixir.TranscriptApiTest do
  use SymphonyElixir.TestSupport

  import Phoenix.ConnTest

  alias SymphonyElixir.TranscriptStore

  @endpoint SymphonyElixirWeb.Endpoint

  setup do
    previous_root = Application.get_env(:symphony_elixir, :transcripts_root)
    previous_enabled = Application.get_env(:symphony_elixir, :transcripts_enabled)
    endpoint_config = Application.get_env(:symphony_elixir, SymphonyElixirWeb.Endpoint, [])
    root = temp_path("symphony-transcript-api")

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

    {:ok, root: root}
  end

  test "transcript API exposes bounded issue and session pagination without storage metadata" do
    issue = transcript_issue()

    persist_session(issue, "session-601-a", ~U[2026-08-22 01:00:00Z])
    persist_session(issue, "session-601-b", ~U[2026-08-22 02:00:00Z])

    issue_payload =
      build_conn()
      |> get("/api/v1/#{issue.identifier}/transcript?limit=1&cursor=0")
      |> json_response(200)

    assert issue_payload["issue_identifier"] == issue.identifier

    assert issue_payload["page"] == %{
             "limit" => 1,
             "cursor" => 0,
             "next_cursor" => 1,
             "has_more" => true
           }

    assert [session_summary] = issue_payload["sessions"]
    assert session_summary["session_id"] == "session-601-b"
    assert session_summary["url"] == "/api/v1/sessions/session-601-b"
    assert session_summary["ndjson_url"] == "/api/v1/sessions/session-601-b/ndjson"
    refute Map.has_key?(session_summary, "file_name")

    second_issue_page =
      build_conn()
      |> get("/api/v1/#{issue.identifier}/transcript?limit=1&cursor=1")
      |> json_response(200)

    assert [second_session] = second_issue_page["sessions"]
    assert second_session["session_id"] == "session-601-a"
    refute second_issue_page["page"]["has_more"]
    assert second_issue_page["page"]["next_cursor"] == nil

    first_session_page =
      build_conn()
      |> get("/api/v1/sessions/session-601-b?limit=1&order=asc")
      |> json_response(200)

    assert [%{"sequence" => 1}] = first_session_page["events"]
    assert first_session_page["page"]["has_more"]
    assert first_session_page["page"]["next_cursor"] == 1

    second_session_page =
      build_conn()
      |> get("/api/v1/sessions/session-601-b?limit=1&order=asc&cursor=1")
      |> json_response(200)

    assert [%{"sequence" => 2}] = second_session_page["events"]
    refute second_session_page["page"]["has_more"]

    ndjson_conn = get(build_conn(), "/api/v1/sessions/session-601-b/ndjson")
    ndjson = response(ndjson_conn, 200)

    assert Plug.Conn.get_resp_header(ndjson_conn, "content-type") == [
             "application/x-ndjson; charset=utf-8"
           ]

    assert ndjson |> String.split("\n", trim: true) |> length() == 2
    assert ndjson =~ ~s("session_id":"session-601-b")
  end

  test "transcript API returns stable errors for missing resources and invalid queries" do
    assert json_response(get(build_conn(), "/api/v1/GH-999/transcript"), 404) == %{
             "error" => %{
               "code" => "transcript_not_found",
               "message" => "Transcript not found"
             }
           }

    assert json_response(get(build_conn(), "/api/v1/sessions/missing-session"), 404) == %{
             "error" => %{"code" => "session_not_found", "message" => "Session not found"}
           }

    assert json_response(get(build_conn(), "/api/v1/sessions/missing-session/ndjson"), 404) == %{
             "error" => %{"code" => "session_not_found", "message" => "Session not found"}
           }

    assert_invalid_query("/api/v1/GH-999/transcript?limit=0")
    assert_invalid_query("/api/v1/GH-999/transcript?limit=501")
    assert_invalid_query("/api/v1/GH-999/transcript?cursor=-1")
    assert_invalid_query("/api/v1/sessions/missing-session?limit=0")
    assert_invalid_query("/api/v1/sessions/missing-session?limit=501")
    assert_invalid_query("/api/v1/sessions/missing-session?cursor=0")
    assert_invalid_query("/api/v1/sessions/missing-session?order=sideways")

    assert json_response(post(build_conn(), "/api/v1/sessions/missing-session", %{}), 405) == %{
             "error" => %{"code" => "method_not_allowed", "message" => "Method not allowed"}
           }
  end

  test "transcript API rejects tampered manifest paths without leaking filesystem details", %{root: root} do
    issue = transcript_issue()
    persist_session(issue, "session-601-tampered", ~U[2026-08-22 03:00:00Z])

    manifest_path = TranscriptStore.manifest_path(issue.identifier)
    manifest = manifest_path |> File.read!() |> Jason.decode!()
    [session] = manifest["sessions"]

    tampered_manifest =
      Map.put(manifest, "sessions", [Map.put(session, "file_name", "../../outside.ndjson")])

    File.write!(manifest_path, Jason.encode!(tampered_manifest))
    File.write!(Path.join(root, "outside.ndjson"), "TOP-SECRET-TRANSCRIPT\n")

    Enum.each(
      [
        "/api/v1/#{issue.identifier}/transcript",
        "/api/v1/sessions/session-601-tampered",
        "/api/v1/sessions/session-601-tampered/ndjson"
      ],
      fn path ->
        conn = get(build_conn(), path)
        body = response(conn, 500)

        assert Jason.decode!(body) == %{
                 "error" => %{
                   "code" => "transcript_read_failed",
                   "message" => "Transcript could not be read"
                 }
               }

        refute body =~ root
        refute body =~ "outside.ndjson"
        refute body =~ "TOP-SECRET-TRANSCRIPT"
      end
    )
  end

  defp persist_session(issue, session_id, started_at) do
    context = %{
      workspace_path: "/tmp/#{session_id}",
      worker_host: "worker-api",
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
               payload: %{"method" => "turn/completed"},
               timestamp: DateTime.add(started_at, 1, :second)
             })
  end

  defp transcript_issue do
    %Issue{
      id: "issue-transcript-api",
      identifier: "GH-601",
      title: "Expose transcript API",
      state: "In Progress"
    }
  end

  defp assert_invalid_query(path) do
    payload = path |> then(&get(build_conn(), &1)) |> json_response(400)
    assert payload["error"]["code"] == "invalid_query_parameter"
  end

  defp restore_application_env(key, nil), do: Application.delete_env(:symphony_elixir, key)
  defp restore_application_env(key, value), do: Application.put_env(:symphony_elixir, key, value)

  defp temp_path(prefix) do
    Path.join(System.tmp_dir!(), "#{prefix}-#{System.unique_integer([:positive])}")
  end
end
