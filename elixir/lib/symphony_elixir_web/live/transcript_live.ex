defmodule SymphonyElixirWeb.TranscriptLive do
  @moduledoc """
  Browser views for durable issue and Codex session transcripts.
  """

  use Phoenix.LiveView, layout: {SymphonyElixirWeb.Layouts, :app}

  alias SymphonyElixirWeb.{ObservabilityPubSub, TranscriptPresenter}

  @issue_limit 100
  @event_limit 100

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      :ok = ObservabilityPubSub.subscribe()
    end

    {:ok, assign(socket, payload: nil, error: nil, resource_id: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, load(socket, params)}
  end

  @impl true
  def handle_info(:observability_updated, socket) do
    params = resource_params(socket.assigns.live_action, socket.assigns.resource_id)
    {:noreply, load(socket, params)}
  end

  @impl true
  def render(%{live_action: :issue} = assigns) do
    ~H"""
    <section class="dashboard-shell">
      <.error_card :if={@error} error={@error} />

      <%= if @payload do %>
        <header class="hero-card">
          <div class="hero-grid">
            <div>
              <p class="eyebrow"><a href="/">Dashboard</a> / Transcript</p>
              <h1 class="hero-title"><%= @payload.issue_identifier %></h1>
              <p class="hero-copy">Persisted Codex sessions and recent events for this issue.</p>
            </div>
            <div class="status-stack">
              <a class="issue-link" href={@payload.transcript_url}>Transcript JSON</a>
            </div>
          </div>
        </header>

        <section class="metric-grid">
          <article class="metric-card">
            <p class="metric-label">Sessions</p>
            <p class="metric-value numeric"><%= length(@payload.sessions) %></p>
            <p class="metric-detail">Persisted sessions on this page.</p>
          </article>
          <article class="metric-card">
            <p class="metric-label">Recent events</p>
            <p class="metric-value numeric"><%= length(@payload.recent_events) %></p>
            <p class="metric-detail">Latest durable events across the issue.</p>
          </article>
          <article class="metric-card">
            <p class="metric-label">Persistence</p>
            <p class="metric-value"><%= if @payload.enabled, do: "Enabled", else: "Disabled" %></p>
            <p class="metric-detail">Transcript files live outside issue workspaces.</p>
          </article>
        </section>

        <section class="section-card">
          <div class="section-header">
            <div>
              <h2 class="section-title">Sessions</h2>
              <p class="section-copy">Open a session to inspect ordered events and raw payloads.</p>
            </div>
          </div>

          <%= if @payload.sessions == [] do %>
            <p class="empty-state">No sessions have been recorded for this issue.</p>
          <% else %>
            <div class="table-wrap">
              <table class="data-table">
                <thead>
                  <tr>
                    <th>Session</th>
                    <th>Status</th>
                    <th>Started</th>
                    <th>Events</th>
                    <th>Last update</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={session <- @payload.sessions}>
                    <td>
                      <a class="issue-link mono" href={session_ui_path(session.session_id)}>
                        <%= session.session_id %>
                      </a>
                    </td>
                    <td><%= session.status || "n/a" %></td>
                    <td class="mono"><%= session.started_at || "n/a" %></td>
                    <td class="numeric"><%= session.event_count || 0 %></td>
                    <td><%= session.last_summary || session.last_event || "n/a" %></td>
                  </tr>
                </tbody>
              </table>
            </div>
          <% end %>
        </section>

        <section class="section-card">
          <div class="section-header">
            <div>
              <h2 class="section-title">Recent issue events</h2>
              <p class="section-copy">Latest durable transcript activity across sessions.</p>
            </div>
          </div>

          <%= if @payload.recent_events == [] do %>
            <p class="empty-state">No transcript events have been captured yet.</p>
          <% else %>
            <div class="table-wrap">
              <table class="data-table">
                <thead>
                  <tr><th>At</th><th>Session</th><th>Event</th><th>Method</th><th>Summary</th></tr>
                </thead>
                <tbody>
                  <tr :for={event <- @payload.recent_events}>
                    <td class="mono"><%= event["ts"] || "n/a" %></td>
                    <td class="mono"><%= event["session_id"] || "n/a" %></td>
                    <td><%= event["event"] || "n/a" %></td>
                    <td class="mono"><%= event["method"] || "n/a" %></td>
                    <td><%= event["summary"] || "n/a" %></td>
                  </tr>
                </tbody>
              </table>
            </div>
          <% end %>
        </section>
      <% end %>
    </section>
    """
  end

  def render(%{live_action: :session} = assigns) do
    ~H"""
    <section class="dashboard-shell">
      <.error_card :if={@error} error={@error} />

      <%= if @payload do %>
        <header class="hero-card">
          <div class="hero-grid">
            <div>
              <p class="eyebrow">
                <a href="/">Dashboard</a> /
                <a href={issue_ui_path(@payload.issue_identifier)}><%= @payload.issue_identifier %></a> /
                Session
              </p>
              <h1 class="hero-title mono"><%= @payload.session.session_id %></h1>
              <p class="hero-copy">Ordered durable Codex events for this session.</p>
            </div>
            <div class="status-stack">
              <a class="issue-link" href={@payload.session.url}>Session JSON</a>
              <a class="issue-link" href={@payload.session.ndjson_url}>Raw NDJSON</a>
            </div>
          </div>
        </header>

        <section class="metric-grid">
          <article class="metric-card">
            <p class="metric-label">Status</p>
            <p class="metric-value"><%= @payload.session.status || "n/a" %></p>
            <p class="metric-detail">Last persisted session status.</p>
          </article>
          <article class="metric-card">
            <p class="metric-label">Events</p>
            <p class="metric-value numeric"><%= @payload.session.event_count || length(@payload.events) %></p>
            <p class="metric-detail">Total events reported by the session manifest.</p>
          </article>
          <article class="metric-card">
            <p class="metric-label">Worker</p>
            <p class="metric-value mono"><%= @payload.session.worker_host || "local" %></p>
            <p class="metric-detail"><%= @payload.session.workspace_path || "workspace unavailable" %></p>
          </article>
        </section>

        <section class="section-card">
          <div class="section-header">
            <div>
              <h2 class="section-title">Session events</h2>
              <p class="section-copy">Newest events first; raw payloads remain inspectable without altering the API contract.</p>
            </div>
          </div>

          <%= if @payload.events == [] do %>
            <p class="empty-state">No events recorded for this session.</p>
          <% else %>
            <div class="table-wrap">
              <table class="data-table transcript-table">
                <thead>
                  <tr><th>Seq</th><th>At</th><th>Event</th><th>Method</th><th>Summary / payload</th></tr>
                </thead>
                <tbody>
                  <tr :for={event <- @payload.events}>
                    <td class="numeric"><%= event["sequence"] %></td>
                    <td class="mono"><%= event["ts"] || "n/a" %></td>
                    <td><%= event["event"] || "n/a" %></td>
                    <td class="mono"><%= event["method"] || "n/a" %></td>
                    <td>
                      <div class="detail-stack">
                        <span><%= event["summary"] || "n/a" %></span>
                        <details>
                          <summary>Raw payload</summary>
                          <pre class="code-panel"><%= inspect(event["data"], pretty: true, limit: :infinity) %></pre>
                        </details>
                      </div>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          <% end %>
        </section>
      <% end %>
    </section>
    """
  end

  attr(:error, :map, required: true)

  defp error_card(assigns) do
    ~H"""
    <section class="error-card">
      <h2 class="error-title">Transcript unavailable</h2>
      <p class="error-copy"><strong><%= @error.code %>:</strong> <%= @error.message %></p>
      <p class="error-copy"><a href="/">Return to dashboard</a></p>
    </section>
    """
  end

  defp load(%{assigns: %{live_action: :issue}} = socket, %{"issue_identifier" => identifier}) do
    socket
    |> assign(:resource_id, identifier)
    |> assign_result(TranscriptPresenter.issue_payload(identifier, limit: @issue_limit, cursor: 0))
  end

  defp load(%{assigns: %{live_action: :session}} = socket, %{"session_id" => session_id}) do
    socket
    |> assign(:resource_id, session_id)
    |> assign_result(TranscriptPresenter.session_payload(session_id, limit: @event_limit, order: :desc))
  end

  defp assign_result(socket, {:ok, payload}), do: assign(socket, payload: payload, error: nil)

  defp assign_result(socket, {:error, reason}) do
    assign(socket, payload: nil, error: error_payload(reason))
  end

  defp error_payload(:transcript_not_found), do: %{code: "transcript_not_found", message: "Transcript not found"}
  defp error_payload(:session_not_found), do: %{code: "session_not_found", message: "Session not found"}
  defp error_payload(_reason), do: %{code: "transcript_read_failed", message: "Transcript could not be read"}

  defp resource_params(:issue, identifier), do: %{"issue_identifier" => identifier}
  defp resource_params(:session, session_id), do: %{"session_id" => session_id}

  defp issue_ui_path(identifier), do: "/issues/#{URI.encode(identifier)}"
  defp session_ui_path(session_id), do: "/sessions/#{URI.encode(session_id)}"
end
