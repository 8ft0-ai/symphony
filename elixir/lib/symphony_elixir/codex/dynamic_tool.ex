defmodule SymphonyElixir.Codex.DynamicTool do
  @moduledoc """
  Dispatches Symphony-owned and tracker-provided client-side tool calls.
  """

  alias SymphonyElixir.{RunDisposition, Tracker}

  @report_run_outcome_tool "report_run_outcome"
  @report_run_outcome_description """
  Report the machine-readable outcome of the current unattended Symphony run.
  Use blocked only for a real operator or external dependency blocker, and failed
  when the run ended unsuccessfully but may be retried.
  """
  @report_run_outcome_input_schema %{
    "type" => "object",
    "additionalProperties" => false,
    "required" => ["status", "summary"],
    "properties" => %{
      "status" => %{
        "type" => "string",
        "enum" => ["completed", "blocked", "failed"]
      },
      "summary" => %{"type" => "string"},
      "reason_code" => %{
        "type" => ["string", "null"],
        "description" => "Stable snake_case reason code; required for blocked and failed outcomes."
      },
      "retryable" => %{
        "type" => ["boolean", "null"],
        "description" => "Defaults false for completed/blocked and true for failed."
      },
      "clearance_hint" => %{
        "type" => ["string", "null"],
        "description" => "What must change before a blocked run should be retried."
      },
      "details" => %{
        "type" => ["object", "null"],
        "additionalProperties" => true
      }
    }
  }

  @spec execute(String.t() | nil, term(), map(), keyword()) :: map()
  def execute(tool, arguments, binding, opts \\ []) do
    case tool do
      @report_run_outcome_tool -> execute_report_run_outcome(arguments, opts)
      _ -> Tracker.execute_bound_agent_tool(tracker_binding(binding), tool, arguments, opts)
    end
  end

  @spec bind() :: map()
  def bind do
    tracker_binding = Tracker.bind_agent_tools()

    %{
      tracker_binding: tracker_binding,
      tool_specs: [report_run_outcome_spec() | tracker_binding.tool_specs],
      secret_environment_names: tracker_binding.secret_environment_names
    }
  end

  defp report_run_outcome_spec do
    %{
      "name" => @report_run_outcome_tool,
      "description" => @report_run_outcome_description,
      "inputSchema" => @report_run_outcome_input_schema
    }
  end

  defp tracker_binding(%{tracker_binding: binding}) when is_map(binding), do: binding
  defp tracker_binding(binding), do: binding

  defp execute_report_run_outcome(arguments, opts) do
    reporter = Keyword.get(opts, :run_outcome_reporter, &RunDisposition.store_reported/1)

    case RunDisposition.normalize_report_arguments(arguments) do
      {:ok, disposition} ->
        case reporter.(disposition) do
          :ok -> success_response(RunDisposition.to_map(disposition))
          {:error, reason} -> failure_response("Unable to record run outcome: #{inspect(reason)}")
          other -> failure_response("Unable to record run outcome: #{inspect(other)}")
        end

      {:error, reason} ->
        failure_response("Invalid run outcome: #{reason}")
    end
  end

  defp success_response(disposition) do
    output = Jason.encode!(%{"recorded" => disposition})
    dynamic_tool_response(true, output)
  end

  defp failure_response(message) do
    output = Jason.encode!(%{"error" => %{"message" => message}})
    dynamic_tool_response(false, output)
  end

  defp dynamic_tool_response(success, output) do
    %{
      "success" => success,
      "output" => output,
      "contentItems" => [%{"type" => "inputText", "text" => output}]
    }
  end
end
