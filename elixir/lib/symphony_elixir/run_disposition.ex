defmodule SymphonyElixir.RunDisposition do
  @moduledoc """
  Structured, machine-readable outcome for one unattended Symphony agent run.
  """

  @reported_key {__MODULE__, :reported_run_outcome}
  @enforce_keys [:status, :retryable]
  defstruct [
    :status,
    :reason_code,
    :summary,
    :clearance_hint,
    :reported_at,
    details: %{},
    retryable: false
  ]

  @type status :: :completed | :blocked | :failed
  @type t :: %__MODULE__{
          status: status(),
          reason_code: String.t() | nil,
          summary: String.t() | nil,
          retryable: boolean(),
          clearance_hint: String.t() | nil,
          details: map(),
          reported_at: DateTime.t()
        }

  @allowed_argument_keys ~w[status summary reason_code retryable clearance_hint details]

  @spec completed(map()) :: t()
  def completed(metadata \\ %{}) when is_map(metadata) do
    build(:completed, nil, metadata, false)
  end

  @spec blocked(String.t(), map()) :: t()
  def blocked(reason_code, metadata \\ %{}) when is_binary(reason_code) and is_map(metadata) do
    build(:blocked, normalize_reason_code(reason_code), metadata, false)
  end

  @spec failed(String.t(), map()) :: t()
  def failed(reason_code, metadata \\ %{}) when is_binary(reason_code) and is_map(metadata) do
    retryable = metadata_value(metadata, :retryable, true) == true
    build(:failed, normalize_reason_code(reason_code), metadata, retryable)
  end

  @spec blocked?(term()) :: boolean()
  def blocked?(%__MODULE__{status: :blocked}), do: true
  def blocked?(_value), do: false

  @spec failed?(term()) :: boolean()
  def failed?(%__MODULE__{status: :failed}), do: true
  def failed?(_value), do: false

  @spec default_completed_summary() :: String.t()
  def default_completed_summary, do: "Codex turn completed normally."

  @spec store_reported(t()) :: :ok
  def store_reported(%__MODULE__{} = disposition) do
    Process.put(@reported_key, disposition)
    :ok
  end

  @spec take_reported() :: t() | nil
  def take_reported do
    Process.delete(@reported_key)
  end

  @spec clear_reported() :: :ok
  def clear_reported do
    Process.delete(@reported_key)
    :ok
  end

  @spec normalize_report_arguments(term()) :: {:ok, t()} | {:error, atom()}
  def normalize_report_arguments(arguments) when is_map(arguments) do
    with :ok <- validate_allowed_keys(arguments),
         {:ok, status} <- normalize_status(value(arguments, "status")),
         {:ok, summary} <- required_text(value(arguments, "summary"), :missing_report_summary),
         {:ok, reason_code} <- optional_reason_code(value(arguments, "reason_code")),
         {:ok, retryable} <- normalize_retryable(status, value(arguments, "retryable")),
         {:ok, clearance_hint} <- optional_text(value(arguments, "clearance_hint")),
         {:ok, details} <- normalize_details(value(arguments, "details")),
         :ok <- validate_shape(status, reason_code, retryable) do
      metadata = %{
        summary: summary,
        retryable: retryable,
        clearance_hint: clearance_hint,
        details: details,
        reported_at: DateTime.utc_now()
      }

      disposition =
        case status do
          :completed -> completed(metadata)
          :blocked -> blocked(reason_code, metadata)
          :failed -> failed(reason_code, metadata)
        end

      {:ok, disposition}
    end
  end

  def normalize_report_arguments(_arguments), do: {:error, :invalid_report_arguments}

  @spec from_app_server_error(term()) :: t()
  def from_app_server_error({:mcp_elicitation_required, payload}) do
    blocked("mcp_elicitation_required", %{
      summary: payload_summary(payload, "MCP elicitation requires operator approval."),
      clearance_hint: "Allow the requested MCP action or rerun interactively.",
      details: %{"payload" => payload}
    })
  end

  def from_app_server_error({:approval_required, payload}) do
    blocked("approval_required", %{
      summary: payload_summary(payload, "Command approval is required in unattended mode."),
      clearance_hint: "Grant the required approval or adjust the workflow for unattended execution.",
      details: %{"payload" => payload}
    })
  end

  def from_app_server_error({:turn_input_required, payload}) do
    blocked("turn_input_required", %{
      summary: payload_summary(payload, "Codex requested input that unattended mode cannot provide."),
      clearance_hint: "Provide the missing context in the tracker item or rerun interactively.",
      details: %{"payload" => payload}
    })
  end

  def from_app_server_error(:turn_timeout) do
    failed("turn_timeout", %{summary: "Codex turn timed out before completion.", retryable: true})
  end

  def from_app_server_error({:port_exit, status}) do
    failed("codex_port_exit", %{
      summary: "Codex app-server exited unexpectedly.",
      retryable: true,
      details: %{"status" => status}
    })
  end

  def from_app_server_error({:turn_failed, payload}) do
    failed("turn_failed", %{
      summary: payload_summary(payload, "Codex reported a failed turn."),
      retryable: true,
      details: %{"payload" => payload}
    })
  end

  def from_app_server_error({:turn_cancelled, payload}) do
    failed("turn_cancelled", %{
      summary: payload_summary(payload, "Codex cancelled the turn."),
      retryable: true,
      details: %{"payload" => payload}
    })
  end

  def from_app_server_error({:issue_state_refresh_failed, reason}) do
    failed("issue_state_refresh_failed", %{
      summary: "Refreshing the tracker item after a turn failed.",
      retryable: true,
      details: %{"reason" => inspect(reason)}
    })
  end

  def from_app_server_error(reason) do
    failed("agent_run_failed", %{
      summary: "Agent run failed unexpectedly.",
      retryable: true,
      details: %{"reason" => inspect(reason)}
    })
  end

  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = disposition) do
    %{
      status: disposition.status,
      reason_code: disposition.reason_code,
      summary: disposition.summary,
      retryable: disposition.retryable,
      clearance_hint: disposition.clearance_hint,
      details: disposition.details,
      reported_at: disposition.reported_at
    }
  end

  defp build(status, reason_code, metadata, retryable) do
    %__MODULE__{
      status: status,
      reason_code: reason_code,
      summary: normalize_text(metadata_value(metadata, :summary)),
      retryable: retryable,
      clearance_hint: normalize_optional_text(metadata_value(metadata, :clearance_hint)),
      details: normalize_details_value(metadata_value(metadata, :details, %{})),
      reported_at: metadata_value(metadata, :reported_at, DateTime.utc_now())
    }
  end

  defp validate_allowed_keys(arguments) do
    invalid? =
      arguments
      |> Map.keys()
      |> Enum.any?(&(to_string(&1) not in @allowed_argument_keys))

    if invalid?, do: {:error, :invalid_report_arguments}, else: :ok
  end

  defp normalize_status("completed"), do: {:ok, :completed}
  defp normalize_status("blocked"), do: {:ok, :blocked}
  defp normalize_status("failed"), do: {:ok, :failed}

  defp normalize_status(status) when is_atom(status) do
    status |> Atom.to_string() |> normalize_status()
  end

  defp normalize_status(status) when is_binary(status) do
    status |> String.trim() |> String.downcase() |> normalize_status()
  end

  defp normalize_status(_status), do: {:error, :invalid_report_status}

  defp required_text(value, missing_error) do
    case optional_text(value) do
      {:ok, nil} -> {:error, missing_error}
      result -> result
    end
  end

  defp optional_text(nil), do: {:ok, nil}

  defp optional_text(value) when is_binary(value) do
    case normalize_optional_text(value) do
      nil -> {:error, :invalid_report_text}
      text -> {:ok, text}
    end
  end

  defp optional_text(_value), do: {:error, :invalid_report_text}

  defp optional_reason_code(nil), do: {:ok, nil}

  defp optional_reason_code(value) when is_binary(value) do
    normalized = normalize_reason_code(value)

    if normalized != "" and String.match?(normalized, ~r/^[a-z0-9_]+$/) do
      {:ok, normalized}
    else
      {:error, :invalid_report_reason_code}
    end
  end

  defp optional_reason_code(_value), do: {:error, :invalid_report_reason_code}

  defp normalize_retryable(:completed, nil), do: {:ok, false}
  defp normalize_retryable(:blocked, nil), do: {:ok, false}
  defp normalize_retryable(:failed, nil), do: {:ok, true}
  defp normalize_retryable(_status, value) when is_boolean(value), do: {:ok, value}
  defp normalize_retryable(_status, _value), do: {:error, :invalid_report_retryable}

  defp normalize_details(nil), do: {:ok, %{}}
  defp normalize_details(details) when is_map(details), do: {:ok, details}
  defp normalize_details(_details), do: {:error, :invalid_report_details}

  defp validate_shape(:completed, nil, false), do: :ok
  defp validate_shape(:completed, _reason_code, _retryable), do: {:error, :invalid_completed_report}

  defp validate_shape(:blocked, reason_code, false) when is_binary(reason_code), do: :ok
  defp validate_shape(:blocked, nil, _retryable), do: {:error, :missing_report_reason_code}
  defp validate_shape(:blocked, _reason_code, true), do: {:error, :invalid_report_retryable}

  defp validate_shape(:failed, reason_code, retryable)
       when is_binary(reason_code) and is_boolean(retryable),
       do: :ok

  defp validate_shape(:failed, nil, _retryable), do: {:error, :missing_report_reason_code}

  defp value(arguments, key) do
    atom_key =
      case key do
        "status" -> :status
        "summary" -> :summary
        "reason_code" -> :reason_code
        "retryable" -> :retryable
        "clearance_hint" -> :clearance_hint
        "details" -> :details
      end

    Map.get(arguments, key) || Map.get(arguments, atom_key)
  end

  defp metadata_value(metadata, key, default \\ nil) do
    Map.get(metadata, key, Map.get(metadata, Atom.to_string(key), default))
  end

  defp normalize_reason_code(value) do
    value
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9_]+/, "_")
    |> String.trim("_")
  end

  defp normalize_text(value) when is_binary(value), do: String.trim(value)
  defp normalize_text(_value), do: nil

  defp normalize_optional_text(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  defp normalize_optional_text(_value), do: nil

  defp normalize_details_value(details) when is_map(details), do: details
  defp normalize_details_value(_details), do: %{}

  defp payload_summary(payload, fallback) when is_map(payload) do
    candidates = [
      Map.get(payload, "message"),
      Map.get(payload, :message),
      get_in(payload, ["params", "message"]),
      get_in(payload, [:params, :message])
    ]

    Enum.find_value(candidates, fn
      value when is_binary(value) -> normalize_optional_text(value)
      _ -> nil
    end) || fallback
  end

  defp payload_summary(_payload, fallback), do: fallback
end
