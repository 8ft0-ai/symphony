defmodule SymphonyElixirWeb.TranscriptPresenter do
  @moduledoc """
  Projects durable Codex transcript data into stable observability API payloads.
  """

  alias SymphonyElixir.TranscriptStore

  @default_limit 50
  @max_limit 500

  @spec issue_payload(String.t(), keyword()) ::
          {:ok, map()} | {:error, :transcript_not_found | :invalid_transcript_metadata | term()}
  def issue_payload(issue_identifier, opts \\ []) when is_binary(issue_identifier) do
    limit = normalize_limit(Keyword.get(opts, :limit, @default_limit))
    cursor = normalize_cursor(Keyword.get(opts, :cursor))

    with :ok <- validate_issue_identifier(issue_identifier),
         {:ok, sessions} <- TranscriptStore.list_issue_sessions(issue_identifier),
         :ok <- validate_session_metadata(sessions),
         {:ok, recent_events} <- TranscriptStore.recent_events(issue_identifier) do
      build_issue_payload(issue_identifier, sessions, recent_events, limit, cursor)
    end
  end

  @spec session_payload(String.t(), keyword()) ::
          {:ok, map()} | {:error, :session_not_found | :invalid_transcript_metadata | term()}
  def session_payload(session_id, opts \\ []) when is_binary(session_id) do
    with {:ok, %{session: session}} <- TranscriptStore.get_session(session_id),
         :ok <- validate_session_metadata(session),
         {:ok, payload} <- TranscriptStore.read_session_events(session_id, opts) do
      {:ok,
       %{
         enabled: TranscriptStore.enabled?(),
         issue_identifier: payload.issue_identifier,
         session: session_summary(payload.issue_identifier, payload.session),
         events: payload.events,
         page: payload.page
       }}
    end
  end

  @spec validate_session_metadata(map() | [map()]) :: :ok | {:error, :invalid_transcript_metadata}
  def validate_session_metadata(sessions) when is_list(sessions) do
    if Enum.all?(sessions, &valid_session_metadata?/1),
      do: :ok,
      else: {:error, :invalid_transcript_metadata}
  end

  def validate_session_metadata(session) when is_map(session) do
    if valid_session_metadata?(session),
      do: :ok,
      else: {:error, :invalid_transcript_metadata}
  end

  def validate_session_metadata(_session), do: {:error, :invalid_transcript_metadata}

  defp build_issue_payload(issue_identifier, [], _recent_events, _limit, _cursor) do
    if TranscriptStore.enabled?() do
      {:error, :transcript_not_found}
    else
      {:ok, empty_issue_payload(issue_identifier)}
    end
  end

  defp build_issue_payload(issue_identifier, sessions, recent_events, limit, cursor) do
    page_sessions = sessions |> Enum.drop(cursor) |> Enum.take(limit)
    next_offset = cursor + length(page_sessions)
    has_more = length(sessions) > next_offset

    {:ok,
     %{
       enabled: TranscriptStore.enabled?(),
       issue_identifier: issue_identifier,
       transcript_url: issue_transcript_url(issue_identifier),
       sessions: Enum.map(page_sessions, &session_summary(issue_identifier, &1)),
       recent_events: recent_events,
       page: %{
         limit: limit,
         cursor: cursor,
         next_cursor: if(has_more, do: next_offset, else: nil),
         has_more: has_more
       }
     }}
  end

  defp empty_issue_payload(issue_identifier) do
    %{
      enabled: false,
      issue_identifier: issue_identifier,
      transcript_url: issue_transcript_url(issue_identifier),
      sessions: [],
      recent_events: [],
      page: %{limit: @default_limit, cursor: 0, next_cursor: nil, has_more: false}
    }
  end

  defp session_summary(issue_identifier, session) do
    session_id = session["session_id"]

    %{
      session_id: session_id,
      thread_id: session["thread_id"],
      turn_id: session["turn_id"],
      status: session["status"],
      started_at: session["started_at"],
      ended_at: session["ended_at"],
      event_count: session["event_count"],
      worker_host: session["worker_host"],
      workspace_path: session["workspace_path"],
      last_event: session["last_event"],
      last_method: session["last_method"],
      last_summary: session["last_summary"],
      last_event_at: session["last_event_at"],
      url: session_url(session_id),
      ndjson_url: session_ndjson_url(session_id),
      issue_transcript_url: issue_transcript_url(issue_identifier)
    }
  end

  defp valid_session_metadata?(%{"file_name" => file_name, "session_id" => session_id})
       when is_binary(file_name) and is_binary(session_id) do
    safe_leaf?(file_name) and String.ends_with?(file_name, ".ndjson")
  end

  defp valid_session_metadata?(_session), do: false

  defp validate_issue_identifier(issue_identifier) do
    if issue_identifier in ["", ".", ".."],
      do: {:error, :invalid_transcript_metadata},
      else: :ok
  end

  defp safe_leaf?(value) when is_binary(value) do
    value not in ["", ".", ".."] and
      Path.basename(value) == value and
      not String.contains?(value, "\\")
  end

  defp issue_transcript_url(issue_identifier), do: "/api/v1/#{URI.encode(issue_identifier)}/transcript"
  defp session_url(session_id), do: "/api/v1/sessions/#{URI.encode(session_id)}"
  defp session_ndjson_url(session_id), do: "/api/v1/sessions/#{URI.encode(session_id)}.ndjson"

  defp normalize_limit(limit) when is_integer(limit) and limit > 0, do: min(limit, @max_limit)
  defp normalize_limit(_limit), do: @default_limit

  defp normalize_cursor(cursor) when is_integer(cursor) and cursor >= 0, do: cursor
  defp normalize_cursor(_cursor), do: 0
end
