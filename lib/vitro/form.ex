defmodule Vitro.Form do
  @moduledoc """
  Immutable form state and synchronous rule-based validation for Vitro UIs.

  Tracks field `values`, validation `rules`, per-field `errors`, `touched`
  fields, and `dirty?` modification status without external dependencies.
  """

  @typedoc "Built-in field validation rule."
  @type rule ::
          :required
          | {:min_length, non_neg_integer()}
          | {:max_length, non_neg_integer()}
          | {:format, Regex.t()}
          | {:custom, (term() -> term()) | (term(), map() -> term())}

  @typedoc "Immutable form state struct."
  @type t :: %__MODULE__{
          values: map(),
          rules: %{optional(term()) => [rule()] | rule()},
          errors: %{optional(term()) => [String.t(), ...]},
          touched: MapSet.t(term()),
          dirty?: boolean()
        }

  defstruct values: %{},
            rules: %{},
            errors: %{},
            touched: MapSet.new(),
            dirty?: false

  @doc """
  Creates a new `%Vitro.Form{}` with `initial_values` and optional `rules`.
  """
  @spec new(map() | keyword(), map() | keyword()) :: t()
  def new(initial_values \\ %{}, rules \\ %{}) do
    %__MODULE__{
      values: to_map(initial_values),
      rules: normalize_rules(rules),
      errors: %{},
      touched: MapSet.new(),
      dirty?: false
    }
  end

  @doc """
  Updates `field` to `value`, marks the form as `dirty?`, and re-validates `field`.
  """
  @spec set_field(t(), term(), term()) :: t()
  def set_field(%__MODULE__{} = form, field, value) do
    next_values = Map.put(form.values, field, value)
    field_rules = Map.get(form.rules, field, [])

    next_errors =
      case validate_field_rules(value, next_values, field_rules) do
        [] -> Map.delete(form.errors, field)
        errs -> Map.put(form.errors, field, errs)
      end

    %{form | values: next_values, errors: next_errors, dirty?: true}
  end

  @doc """
  Marks `field` as having been touched/interacted with by the user.
  """
  @spec touch(t(), term()) :: t()
  def touch(%__MODULE__{} = form, field) do
    %{form | touched: MapSet.put(form.touched, field)}
  end

  @doc """
  Validates all fields declared in `form.rules` and returns the updated form.
  """
  @spec validate(t()) :: t()
  def validate(%__MODULE__{} = form) do
    next_errors =
      Enum.reduce(form.rules, %{}, fn {field, field_rules}, acc ->
        value = Map.get(form.values, field)

        case validate_field_rules(value, form.values, field_rules) do
          [] -> acc
          errs -> Map.put(acc, field, errs)
        end
      end)

    %{form | errors: next_errors}
  end

  @doc """
  Returns `true` if all rules pass for the form's current values.
  """
  @spec valid?(t()) :: boolean()
  def valid?(%__MODULE__{} = form) do
    map_size(validate(form).errors) == 0
  end

  @doc """
  Returns the map of current validation errors keyed by field.
  """
  @spec errors(t()) :: %{optional(term()) => [String.t(), ...]}
  def errors(%__MODULE__{errors: errors}), do: errors

  @doc """
  Returns the first validation error string for `field`, or `nil` if none.
  """
  @spec field_error(t(), term()) :: String.t() | nil
  def field_error(%__MODULE__{errors: errors}, field) do
    case Map.get(errors, field) do
      [first | _] -> first
      msg when is_binary(msg) -> msg
      _ -> nil
    end
  end

  @doc """
  Returns the current form field values map.
  """
  @spec values(t()) :: map()
  def values(%__MODULE__{values: values}), do: values

  ## Private Helpers

  defp to_map(data) when is_map(data), do: data
  defp to_map(data) when is_list(data), do: Map.new(data)

  defp normalize_rules(rules) do
    rules
    |> to_map()
    |> Map.new(fn {field, field_rules} -> {field, List.wrap(field_rules)} end)
  end

  defp validate_field_rules(value, all_values, field_rules) do
    field_rules
    |> List.wrap()
    |> Enum.reduce([], fn rule, acc ->
      case check_rule(rule, value, all_values) do
        :ok -> acc
        {:error, reason} -> [reason | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp check_rule(:required, value, _all_values) do
    if blank?(value), do: {:error, "is required"}, else: :ok
  end

  defp check_rule({:min_length, min}, value, _all_values) when is_integer(min) and min >= 0 do
    cond do
      is_nil(value) ->
        :ok

      is_binary(value) and String.length(value) < min ->
        {:error, "must be at least #{min} characters"}

      is_list(value) and length(value) < min ->
        {:error, "must have at least #{min} items"}

      true ->
        :ok
    end
  end

  defp check_rule({:max_length, max}, value, _all_values) when is_integer(max) and max >= 0 do
    cond do
      is_binary(value) and String.length(value) > max ->
        {:error, "must be at most #{max} characters"}

      is_list(value) and length(value) > max ->
        {:error, "must have at most #{max} items"}

      true ->
        :ok
    end
  end

  defp check_rule({:format, %Regex{} = regex}, value, _all_values) do
    cond do
      is_nil(value) -> :ok
      is_binary(value) and Regex.match?(regex, value) -> :ok
      is_binary(value) -> {:error, "has invalid format"}
      true -> {:error, "has invalid format"}
    end
  end

  defp check_rule({:custom, fun}, value, _all_values) when is_function(fun, 1) do
    normalize_custom_result(fun.(value))
  end

  defp check_rule({:custom, fun}, value, all_values) when is_function(fun, 2) do
    normalize_custom_result(fun.(value, all_values))
  end

  defp check_rule(other, _value, _all_values) do
    raise ArgumentError, "unknown Vitro.Form validation rule: #{inspect(other)}"
  end

  defp normalize_custom_result(:ok), do: :ok
  defp normalize_custom_result(true), do: :ok
  defp normalize_custom_result(nil), do: :ok
  defp normalize_custom_result(false), do: {:error, "is invalid"}
  defp normalize_custom_result({:error, reason}), do: {:error, to_string(reason)}
  defp normalize_custom_result(reason) when is_binary(reason), do: {:error, reason}

  defp blank?(nil), do: true
  defp blank?(false), do: true
  defp blank?([]), do: true
  defp blank?(val) when is_binary(val), do: String.trim(val) == ""
  defp blank?(_), do: false
end
