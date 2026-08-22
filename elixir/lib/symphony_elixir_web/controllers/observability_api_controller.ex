defmodule SymphonyElixirWeb.ObservabilityApiController do
  @moduledoc """
  JSON API for Symphony observability data.
  """

  use Phoenix.Controller, formats: [:json]

  alias Plug.Conn
  alias SymphonyElixir.TranscriptStore
  alias SymphonyElixirWeb.{Endpoint, Presenter, TranscriptPresenter}

  @max_transcript_limit 500

  @spec state(Conn.t(), map()) :: Conn.t()
  def state(conn, _params) do
    json(conn, Presenter.state_payload(orchestrator(), snapshot_timeout_ms()))
  end

  @spec issue(Conn.t(), map()) :: Conn.t()
  def issue(conn, %{"issue_identifier" => issue_identifier}) do
    case Presenter.issue_payload(issue_identifier, orchestrator(), snapshot_timeout_ms()) do
      {:ok, payload} ->
        json(conn, payload)

      {:error, :issue_not_found} ->
        error_response(conn, 404, "issue_not_found", "Issue not found")
    end
  end

  @spec transcript(Conn.t(), map()) :: Conn.t()
  def transcript(conn, %{"issue_identifier" => issue_identifier} = params) do
    with {:ok, limit} <- bounded_positive_integer_param(params, "limit", 50),
         {:ok, cursor} <- non_negative_integer_param(params, "cursor", 0),
         {:ok, payload} <-
           TranscriptPresenter.issue_payload(issue_identifier, limit: limit, cursor: cursor) do
      json(conn, payload)
    else
      {:error, :transcript_not_found} ->
        error_response(conn, 404, "transcript_not_found", "Transcript not found")

      {:error, :invalid_query_parameter} ->
        error_response(conn, 400, "invalid_query_parameter", "Invalid transcript query parameter")

      {:error, _reason} ->
        transcript_read_failed(conn)
    end
  end

  @spec session(Conn.t(), map()) :: Conn.t()
  def session(conn, %{"session_id" => session_id} = params) do
    with {:ok, limit} <- bounded_positive_integer_param(params, "limit", 50),
         {:ok, cursor} <- optional_positive_integer_param(params, "cursor"),
         {:ok, order} <- order_param(params),
         {:ok, payload} <-
           TranscriptPresenter.session_payload(
             session_id,
             session_read_options(limit, cursor, order)
           ) do
      json(conn, payload)
    else
      {:error, :session_not_found} ->
        error_response(conn, 404, "session_not_found", "Session not found")

      {:error, :invalid_query_parameter} ->
        error_response(conn, 400, "invalid_query_parameter", "Invalid session query parameter")

      {:error, _reason} ->
        transcript_read_failed(conn)
    end
  end

  @spec session_ndjson(Conn.t(), map()) :: Conn.t()
  def session_ndjson(conn, %{"session_id" => session_id}) do
    with {:ok, %{session: session}} <- TranscriptStore.get_session(session_id),
         :ok <- TranscriptPresenter.validate_session_metadata(session),
         {:ok, %{content: content}} <- TranscriptStore.read_session_ndjson(session_id) do
      conn
      |> put_resp_content_type("application/x-ndjson")
      |> Conn.send_resp(200, content)
    else
      {:error, :session_not_found} ->
        error_response(conn, 404, "session_not_found", "Session not found")

      {:error, _reason} ->
        transcript_read_failed(conn)
    end
  end

  @spec refresh(Conn.t(), map()) :: Conn.t()
  def refresh(conn, _params) do
    case Presenter.refresh_payload(orchestrator()) do
      {:ok, payload} ->
        conn
        |> put_status(202)
        |> json(payload)

      {:error, :unavailable} ->
        error_response(conn, 503, "orchestrator_unavailable", "Orchestrator is unavailable")
    end
  end

  @spec method_not_allowed(Conn.t(), map()) :: Conn.t()
  def method_not_allowed(conn, _params) do
    error_response(conn, 405, "method_not_allowed", "Method not allowed")
  end

  @spec not_found(Conn.t(), map()) :: Conn.t()
  def not_found(conn, _params) do
    error_response(conn, 404, "not_found", "Route not found")
  end

  defp session_read_options(limit, cursor, order) do
    [limit: limit, order: order]
    |> maybe_put_cursor(cursor)
  end

  defp maybe_put_cursor(opts, nil), do: opts
  defp maybe_put_cursor(opts, cursor), do: Keyword.put(opts, :cursor, cursor)

  defp bounded_positive_integer_param(params, key, default) do
    parse_integer_param(
      Map.get(params, key),
      default,
      &(&1 > 0 and &1 <= @max_transcript_limit)
    )
  end

  defp non_negative_integer_param(params, key, default) do
    parse_integer_param(Map.get(params, key), default, &(&1 >= 0))
  end

  defp optional_positive_integer_param(params, key) do
    case Map.get(params, key) do
      nil -> {:ok, nil}
      value -> parse_integer_param(value, nil, &(&1 > 0))
    end
  end

  defp parse_integer_param(nil, default, _valid?), do: {:ok, default}

  defp parse_integer_param(value, _default, valid?) when is_integer(value) do
    if valid?.(value), do: {:ok, value}, else: {:error, :invalid_query_parameter}
  end

  defp parse_integer_param(value, _default, valid?) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} ->
        if valid?.(integer), do: {:ok, integer}, else: {:error, :invalid_query_parameter}

      _ ->
        {:error, :invalid_query_parameter}
    end
  end

  defp parse_integer_param(_value, _default, _valid?), do: {:error, :invalid_query_parameter}

  defp order_param(params) do
    case Map.get(params, "order", "desc") do
      "asc" -> {:ok, :asc}
      "desc" -> {:ok, :desc}
      _ -> {:error, :invalid_query_parameter}
    end
  end

  defp transcript_read_failed(conn) do
    error_response(conn, 500, "transcript_read_failed", "Transcript could not be read")
  end

  defp error_response(conn, status, code, message) do
    conn
    |> put_status(status)
    |> json(%{error: %{code: code, message: message}})
  end

  defp orchestrator do
    Endpoint.config(:orchestrator) || SymphonyElixir.Orchestrator
  end

  defp snapshot_timeout_ms do
    Endpoint.config(:snapshot_timeout_ms) || 15_000
  end
end
