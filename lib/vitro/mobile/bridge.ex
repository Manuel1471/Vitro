defmodule Vitro.Mobile.Bridge do
  @moduledoc """
  Behaviour for native mobile hardware and platform integrations.

  Abstracts permissions, haptic feedback, system share sheets, local
  notifications, and biometric authentication behind a uniform GenServer-backed
  interface. See `Vitro.Mobile.Bridge.Memory` for an in-memory implementation
  suitable for headless testing and desktop fallback.
  """

  @type server :: GenServer.server()
  @type permission :: :camera | :photos | :notifications | :location
  @type permission_status :: :granted | :denied | :undetermined
  @type haptic_style :: :light | :medium | :heavy | :success | :error

  @type share_payload :: %{
          optional(:text) => String.t(),
          optional(:url) => String.t(),
          optional(:file) => String.t()
        }

  @type notification_spec :: %{
          id: String.t(),
          title: String.t(),
          body: String.t(),
          delay_ms: non_neg_integer()
        }

  @type biometric_result ::
          {:ok, :authenticated} | {:error, :cancelled | :unavailable | :failed}

  @doc """
  Checks the current authorization status for a hardware or OS permission.
  """
  @callback check_permission(server(), permission()) :: {:ok, permission_status()}

  @doc """
  Requests authorization from the OS for `permission`.
  """
  @callback request_permission(server(), atom()) :: {:ok, :granted | :denied}

  @doc """
  Triggers a native haptic feedback impulse with the given `style`.
  """
  @callback haptic(server(), haptic_style()) :: :ok

  @doc """
  Presents the native platform share sheet for `payload`.
  """
  @callback share(server(), share_payload()) :: :ok | {:error, term()}

  @doc """
  Schedules a local notification with the given `notification` specification.
  """
  @callback schedule_notification(server(), notification_spec()) :: :ok | {:error, term()}

  @doc """
  Prompts the user for biometric authentication (Face ID / Touch ID / BiometricPrompt).
  """
  @callback authenticate_biometrics(server(), reason :: String.t()) :: biometric_result()

  defmodule Memory do
    @moduledoc """
    In-memory `Vitro.Mobile.Bridge` implementation for headless testing and
    desktop fallback.

    Records triggered haptics, shares, scheduled notifications, and biometric
    authentication attempts while allowing deterministic configuration of
    permission states and operation outcomes.
    """

    use GenServer

    @behaviour Vitro.Mobile.Bridge

    @valid_permissions [:camera, :photos, :notifications, :location]
    @valid_permission_statuses [:granted, :denied, :undetermined]
    @valid_request_outcomes [:granted, :denied]
    @valid_haptics [:light, :medium, :heavy, :success, :error]
    @valid_biometric_outcomes [
      {:ok, :authenticated},
      {:error, :cancelled},
      {:error, :unavailable},
      {:error, :failed}
    ]

    @type biometric_request :: %{
            reason: String.t(),
            outcome: Vitro.Mobile.Bridge.biometric_result()
          }

    @type state :: %__MODULE__{
            permissions: %{optional(atom()) => Vitro.Mobile.Bridge.permission_status()},
            request_outcomes: %{optional(atom()) => :granted | :denied},
            default_request_outcome: :granted | :denied,
            biometric_outcome: Vitro.Mobile.Bridge.biometric_result(),
            share_outcome: :ok | {:error, term()},
            notification_outcome: :ok | {:error, term()},
            haptics: [Vitro.Mobile.Bridge.haptic_style()],
            shares: [Vitro.Mobile.Bridge.share_payload()],
            notifications: [Vitro.Mobile.Bridge.notification_spec()],
            biometric_requests: [biometric_request()]
          }

    defstruct permissions: %{},
              request_outcomes: %{},
              default_request_outcome: :granted,
              biometric_outcome: {:ok, :authenticated},
              share_outcome: :ok,
              notification_outcome: :ok,
              haptics: [],
              shares: [],
              notifications: [],
              biometric_requests: []

    ## Client API

    @doc """
    Starts a `Vitro.Mobile.Bridge.Memory` GenServer.

    ## Options

      * `:name` - Optional GenServer registration name.
      * `:permissions` - Initial `%{permission => :granted | :denied | :undetermined}` map.
      * `:request_outcomes` - Explicit `%{permission => :granted | :denied}` overrides
        for `request_permission/2`.
      * `:default_request_outcome` - Fallback outcome (`:granted` or `:denied`) when
        requesting an `:undetermined` permission (defaults to `:granted`).
      * `:biometric_outcome` (or `:biometrics`) - Outcome returned by `authenticate_biometrics/2`
        (defaults to `{:ok, :authenticated}`).
      * `:share_outcome` - Outcome returned by `share/2` (defaults to `:ok`).
      * `:notification_outcome` - Outcome returned by `schedule_notification/2`
        (defaults to `:ok`).
    """
    @spec start_link(keyword()) :: GenServer.on_start()
    def start_link(opts \\ []) when is_list(opts) do
      {gen_opts, init_opts} =
        case Keyword.pop(opts, :name) do
          {nil, rest} -> {[], rest}
          {name, rest} -> {[name: name], rest}
        end

      GenServer.start_link(__MODULE__, init_opts, gen_opts)
    end

    @impl Vitro.Mobile.Bridge
    @spec check_permission(
            GenServer.server(),
            Vitro.Mobile.Bridge.permission()
          ) :: {:ok, Vitro.Mobile.Bridge.permission_status()}
    def check_permission(server, permission) when permission in @valid_permissions do
      GenServer.call(server, {:check_permission, permission})
    end

    @impl Vitro.Mobile.Bridge
    @spec request_permission(GenServer.server(), atom()) :: {:ok, :granted | :denied}
    def request_permission(server, permission) when is_atom(permission) do
      GenServer.call(server, {:request_permission, permission})
    end

    @impl Vitro.Mobile.Bridge
    @spec haptic(GenServer.server(), Vitro.Mobile.Bridge.haptic_style()) :: :ok
    def haptic(server, style) when style in @valid_haptics do
      GenServer.call(server, {:haptic, style})
    end

    @impl Vitro.Mobile.Bridge
    @spec share(GenServer.server(), Vitro.Mobile.Bridge.share_payload()) :: :ok | {:error, term()}
    def share(server, payload) when is_map(payload) do
      GenServer.call(server, {:share, payload})
    end

    @impl Vitro.Mobile.Bridge
    @spec schedule_notification(
            GenServer.server(),
            Vitro.Mobile.Bridge.notification_spec()
          ) :: :ok | {:error, term()}
    def schedule_notification(server, notification) when is_map(notification) do
      GenServer.call(server, {:schedule_notification, notification})
    end

    @impl Vitro.Mobile.Bridge
    @spec authenticate_biometrics(GenServer.server(), String.t()) ::
            Vitro.Mobile.Bridge.biometric_result()
    def authenticate_biometrics(server, reason) when is_binary(reason) do
      GenServer.call(server, {:authenticate_biometrics, reason})
    end

    ## Inspection & Configuration API

    @doc """
    Returns all recorded haptic styles in chronological order.
    """
    @spec haptics(GenServer.server()) :: [Vitro.Mobile.Bridge.haptic_style()]
    def haptics(server), do: GenServer.call(server, :haptics)

    @doc """
    Returns all recorded share payloads in chronological order.
    """
    @spec shares(GenServer.server()) :: [Vitro.Mobile.Bridge.share_payload()]
    def shares(server), do: GenServer.call(server, :shares)

    @doc """
    Returns all currently scheduled notifications in chronological order.
    """
    @spec notifications(GenServer.server()) :: [Vitro.Mobile.Bridge.notification_spec()]
    def notifications(server), do: GenServer.call(server, :notifications)

    @doc """
    Returns all recorded biometric authentication attempts in chronological order.
    """
    @spec biometric_requests(GenServer.server()) :: [biometric_request()]
    def biometric_requests(server), do: GenServer.call(server, :biometric_requests)

    @doc """
    Cancels a previously scheduled notification by `id`.
    """
    @spec cancel_notification(GenServer.server(), String.t()) :: :ok | {:error, :not_found}
    def cancel_notification(server, id) when is_binary(id) do
      GenServer.call(server, {:cancel_notification, id})
    end

    @doc """
    Configures the stored status for `permission`.
    """
    @spec set_permission(
            GenServer.server(),
            atom(),
            Vitro.Mobile.Bridge.permission_status()
          ) :: :ok
    def set_permission(server, permission, status)
        when is_atom(permission) and status in @valid_permission_statuses do
      GenServer.call(server, {:set_permission, permission, status})
    end

    @doc """
    Configures the outcome returned by `request_permission/2` for `permission`.
    """
    @spec set_request_outcome(GenServer.server(), atom(), :granted | :denied) :: :ok
    def set_request_outcome(server, permission, outcome)
        when is_atom(permission) and outcome in @valid_request_outcomes do
      GenServer.call(server, {:set_request_outcome, permission, outcome})
    end

    @doc """
    Configures the outcome returned by subsequent `authenticate_biometrics/2` calls.
    """
    @spec set_biometric_outcome(
            GenServer.server(),
            Vitro.Mobile.Bridge.biometric_result()
          ) :: :ok
    def set_biometric_outcome(server, outcome) when outcome in @valid_biometric_outcomes do
      GenServer.call(server, {:set_biometric_outcome, outcome})
    end

    @doc """
    Configures the outcome returned by subsequent `share/2` calls.
    """
    @spec set_share_outcome(GenServer.server(), :ok | {:error, term()}) :: :ok
    def set_share_outcome(server, outcome) when outcome == :ok or elem(outcome, 0) == :error do
      GenServer.call(server, {:set_share_outcome, outcome})
    end

    @doc """
    Configures the outcome returned by subsequent `schedule_notification/2` calls.
    """
    @spec set_notification_outcome(GenServer.server(), :ok | {:error, term()}) :: :ok
    def set_notification_outcome(server, outcome)
        when outcome == :ok or elem(outcome, 0) == :error do
      GenServer.call(server, {:set_notification_outcome, outcome})
    end

    @doc """
    Clears all recorded haptics, shares, notifications, and biometric requests.
    """
    @spec reset(GenServer.server()) :: :ok
    def reset(server), do: GenServer.call(server, :reset)

    @doc """
    Returns a snapshot of the bridge's permissions and recorded operations.
    """
    @spec snapshot(GenServer.server()) :: map()
    def snapshot(server), do: GenServer.call(server, :snapshot)

    ## GenServer Callbacks

    @impl GenServer
    def init(opts) do
      permissions = opts |> Keyword.get(:permissions, %{}) |> validate_permissions!()

      request_outcomes =
        opts |> Keyword.get(:request_outcomes, %{}) |> validate_request_outcomes!()

      default_request_outcome = Keyword.get(opts, :default_request_outcome, :granted)

      biometric_outcome =
        Keyword.get(
          opts,
          :biometric_outcome,
          Keyword.get(opts, :biometrics, {:ok, :authenticated})
        )

      share_outcome = Keyword.get(opts, :share_outcome, :ok)
      notification_outcome = Keyword.get(opts, :notification_outcome, :ok)

      unless default_request_outcome in @valid_request_outcomes do
        raise ArgumentError,
              "invalid default_request_outcome: #{inspect(default_request_outcome)}"
      end

      unless biometric_outcome in @valid_biometric_outcomes do
        raise ArgumentError, "invalid biometric_outcome: #{inspect(biometric_outcome)}"
      end

      {:ok,
       %__MODULE__{
         permissions: permissions,
         request_outcomes: request_outcomes,
         default_request_outcome: default_request_outcome,
         biometric_outcome: biometric_outcome,
         share_outcome: share_outcome,
         notification_outcome: notification_outcome
       }}
    end

    @impl GenServer
    def handle_call({:check_permission, permission}, _from, state) do
      status = Map.get(state.permissions, permission, :undetermined)
      {:reply, {:ok, status}, state}
    end

    def handle_call({:request_permission, permission}, _from, state) do
      outcome = resolve_request_outcome(state, permission)
      new_permissions = Map.put(state.permissions, permission, outcome)
      {:reply, {:ok, outcome}, %{state | permissions: new_permissions}}
    end

    def handle_call({:haptic, style}, _from, state) do
      {:reply, :ok, %{state | haptics: [style | state.haptics]}}
    end

    def handle_call({:share, payload}, _from, state) do
      case validate_share_payload(payload) do
        :ok ->
          case state.share_outcome do
            :ok ->
              {:reply, :ok, %{state | shares: [payload | state.shares]}}

            {:error, _reason} = error ->
              {:reply, error, state}
          end

        {:error, _reason} = error ->
          {:reply, error, state}
      end
    end

    def handle_call({:schedule_notification, notification}, _from, state) do
      case validate_notification(notification) do
        :ok ->
          case state.notification_outcome do
            :ok ->
              {:reply, :ok, %{state | notifications: [notification | state.notifications]}}

            {:error, _reason} = error ->
              {:reply, error, state}
          end

        {:error, _reason} = error ->
          {:reply, error, state}
      end
    end

    def handle_call({:authenticate_biometrics, reason}, _from, state) do
      entry = %{reason: reason, outcome: state.biometric_outcome}

      {:reply, state.biometric_outcome,
       %{state | biometric_requests: [entry | state.biometric_requests]}}
    end

    def handle_call(:haptics, _from, state) do
      {:reply, Enum.reverse(state.haptics), state}
    end

    def handle_call(:shares, _from, state) do
      {:reply, Enum.reverse(state.shares), state}
    end

    def handle_call(:notifications, _from, state) do
      {:reply, Enum.reverse(state.notifications), state}
    end

    def handle_call(:biometric_requests, _from, state) do
      {:reply, Enum.reverse(state.biometric_requests), state}
    end

    def handle_call({:cancel_notification, id}, _from, state) do
      {removed, remaining} = Enum.split_with(state.notifications, &(&1.id == id))

      case removed do
        [] -> {:reply, {:error, :not_found}, state}
        _ -> {:reply, :ok, %{state | notifications: remaining}}
      end
    end

    def handle_call({:set_permission, permission, status}, _from, state) do
      {:reply, :ok, %{state | permissions: Map.put(state.permissions, permission, status)}}
    end

    def handle_call({:set_request_outcome, permission, outcome}, _from, state) do
      {:reply, :ok,
       %{state | request_outcomes: Map.put(state.request_outcomes, permission, outcome)}}
    end

    def handle_call({:set_biometric_outcome, outcome}, _from, state) do
      {:reply, :ok, %{state | biometric_outcome: outcome}}
    end

    def handle_call({:set_share_outcome, outcome}, _from, state) do
      {:reply, :ok, %{state | share_outcome: outcome}}
    end

    def handle_call({:set_notification_outcome, outcome}, _from, state) do
      {:reply, :ok, %{state | notification_outcome: outcome}}
    end

    def handle_call(:reset, _from, state) do
      {:reply, :ok, %{state | haptics: [], shares: [], notifications: [], biometric_requests: []}}
    end

    def handle_call(:snapshot, _from, state) do
      snap = %{
        permissions: state.permissions,
        haptics: Enum.reverse(state.haptics),
        shares: Enum.reverse(state.shares),
        notifications: Enum.reverse(state.notifications),
        biometric_requests: Enum.reverse(state.biometric_requests)
      }

      {:reply, snap, state}
    end

    ## Helpers

    defp resolve_request_outcome(state, permission) do
      case Map.fetch(state.request_outcomes, permission) do
        {:ok, outcome} ->
          outcome

        :error ->
          case Map.get(state.permissions, permission, :undetermined) do
            outcome when outcome in [:granted, :denied] -> outcome
            :undetermined -> state.default_request_outcome
          end
      end
    end

    defp validate_permissions!(permissions) when is_map(permissions) do
      Enum.each(permissions, fn {perm, status} ->
        unless is_atom(perm) and status in @valid_permission_statuses do
          raise ArgumentError,
                "invalid permission entry #{inspect({perm, status})}"
        end
      end)

      permissions
    end

    defp validate_permissions!(other) do
      raise ArgumentError, "invalid permissions map: #{inspect(other)}"
    end

    defp validate_request_outcomes!(outcomes) when is_map(outcomes) do
      Enum.each(outcomes, fn {perm, outcome} ->
        unless is_atom(perm) and outcome in @valid_request_outcomes do
          raise ArgumentError,
                "invalid request_outcome entry #{inspect({perm, outcome})}"
        end
      end)

      outcomes
    end

    defp validate_request_outcomes!(other) do
      raise ArgumentError, "invalid request_outcomes map: #{inspect(other)}"
    end

    defp validate_share_payload(payload) do
      has_content? =
        Enum.any?([:text, :url, :file], fn key ->
          case Map.get(payload, key) do
            val when is_binary(val) and byte_size(val) > 0 -> true
            _ -> false
          end
        end)

      if has_content?, do: :ok, else: {:error, :invalid_share_payload}
    end

    defp validate_notification(%{id: id, title: title, body: body, delay_ms: delay_ms})
         when is_binary(id) and byte_size(id) > 0 and is_binary(title) and is_binary(body) and
                is_integer(delay_ms) and delay_ms >= 0 do
      :ok
    end

    defp validate_notification(_), do: {:error, :invalid_notification}
  end
end
