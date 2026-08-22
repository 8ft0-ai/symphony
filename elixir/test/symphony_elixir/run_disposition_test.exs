defmodule SymphonyElixir.RunDispositionTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.Codex.DynamicTool
  alias SymphonyElixir.RunDisposition

  test "normalizes completed blocked and failed reports" do
    assert {:ok, %RunDisposition{status: :completed, retryable: false, reason_code: nil}} =
             RunDisposition.normalize_report_arguments(%{
               "status" => "completed",
               "summary" => "done"
             })

    assert {:ok,
            %RunDisposition{
              status: :blocked,
              reason_code: "approval_required",
              retryable: false,
              clearance_hint: "grant approval"
            }} =
             RunDisposition.normalize_report_arguments(%{
               "status" => "blocked",
               "summary" => "approval needed",
               "reason_code" => "Approval Required",
               "clearance_hint" => " grant approval "
             })

    assert {:ok, %RunDisposition{status: :failed, reason_code: "temporary_failure", retryable: true}} =
             RunDisposition.normalize_report_arguments(%{
               "status" => "failed",
               "summary" => "temporary failure",
               "reason_code" => "temporary_failure"
             })
  end

  test "rejects inconsistent semantic reports" do
    assert {:error, :missing_report_reason_code} =
             RunDisposition.normalize_report_arguments(%{
               "status" => "blocked",
               "summary" => "blocked"
             })

    assert {:error, :invalid_report_retryable} =
             RunDisposition.normalize_report_arguments(%{
               "status" => "blocked",
               "summary" => "blocked",
               "reason_code" => "operator_needed",
               "retryable" => true
             })

    assert {:error, :invalid_completed_report} =
             RunDisposition.normalize_report_arguments(%{
               "status" => "completed",
               "summary" => "done",
               "reason_code" => "should_not_exist"
             })
  end

  test "maps unattended protocol blockers to non-retryable dispositions" do
    disposition =
      RunDisposition.from_app_server_error({:turn_input_required, %{"message" => "Need owner input"}})

    assert disposition.status == :blocked
    assert disposition.reason_code == "turn_input_required"
    assert disposition.retryable == false
    assert disposition.summary == "Need owner input"
    assert is_binary(disposition.clearance_hint)
  end

  test "Symphony report_run_outcome composes with tracker tools" do
    binding = DynamicTool.bind()

    assert Enum.any?(binding.tool_specs, &(&1["name"] == "report_run_outcome"))
    assert Enum.any?(binding.tool_specs, &(&1["name"] == "linear_graphql"))

    test_pid = self()

    response =
      DynamicTool.execute(
        "report_run_outcome",
        %{
          "status" => "blocked",
          "summary" => "Waiting on an owner decision",
          "reason_code" => "owner_decision_required",
          "clearance_hint" => "Record the decision in the tracker item"
        },
        binding,
        run_outcome_reporter: fn disposition ->
          send(test_pid, {:reported, disposition})
          :ok
        end
      )

    assert response["success"] == true
    assert_received {:reported, %RunDisposition{status: :blocked, reason_code: "owner_decision_required"}}
  end

  test "report_run_outcome stores the disposition in the current agent process by default" do
    :ok = RunDisposition.clear_reported()

    response =
      DynamicTool.execute(
        "report_run_outcome",
        %{
          "status" => "blocked",
          "summary" => "Waiting on external evidence",
          "reason_code" => "external_evidence_required",
          "clearance_hint" => "Attach the evidence to the tracker item"
        },
        DynamicTool.bind()
      )

    assert response["success"] == true

    assert %RunDisposition{
             status: :blocked,
             reason_code: "external_evidence_required",
             retryable: false
           } = RunDisposition.take_reported()

    assert RunDisposition.take_reported() == nil
  end

  test "report_run_outcome rejects invalid blocked retry semantics" do
    response =
      DynamicTool.execute(
        "report_run_outcome",
        %{
          "status" => "blocked",
          "summary" => "Waiting",
          "reason_code" => "owner_decision_required",
          "retryable" => true
        },
        DynamicTool.bind()
      )

    assert response["success"] == false
    assert Jason.decode!(response["output"])["error"]["message"] =~ "invalid_report_retryable"
  end
end
