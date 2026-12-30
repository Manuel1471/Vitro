defmodule Vitro.Theme do
  @moduledoc """
  Design token theme system for Vitro (`:light` and `:dark` modes).

  Provides high-contrast `{:rgba, r, g, b, a}` color palettes alongside
  spacing, typography, and corner-radius scales compatible with
  `Vitro.Protocol` and `Vitro.Layout`.
  """

  defstruct mode: :light,
            colors: %{},
            spacing: %{},
            typography: %{},
            radii: %{}

  @typedoc "Theme color mode."
  @type mode :: :light | :dark

  @typedoc "8-bit per channel RGBA color tuple."
  @type rgba :: {:rgba, 0..255, 0..255, 0..255, 0..255}

  @typedoc "Theme struct containing mode and design token maps."
  @type t :: %__MODULE__{
          mode: mode(),
          colors: %{optional(atom()) => rgba()},
          spacing: %{optional(atom()) => float()},
          typography: %{optional(atom()) => float()},
          radii: %{optional(atom()) => float()}
        }

  @default_spacing %{
    none: 0.0,
    xs: 4.0,
    sm: 8.0,
    md: 12.0,
    lg: 16.0,
    xl: 24.0,
    xxl: 32.0
  }

  @default_typography %{
    xs: 11.0,
    sm: 12.0,
    md: 14.0,
    lg: 16.0,
    xl: 20.0,
    xxl: 24.0,
    title: 28.0
  }

  @default_radii %{
    none: 0.0,
    sm: 4.0,
    md: 6.0,
    lg: 8.0,
    xl: 12.0,
    full: 9999.0
  }

  @light_colors %{
    background: {:rgba, 248, 250, 252, 255},
    surface: {:rgba, 255, 255, 255, 255},
    surface_alt: {:rgba, 241, 245, 249, 255},
    border: {:rgba, 203, 213, 225, 255},
    text: {:rgba, 15, 23, 42, 255},
    text_muted: {:rgba, 71, 85, 105, 255},
    primary: {:rgba, 37, 99, 235, 255},
    primary_text: {:rgba, 255, 255, 255, 255},
    danger: {:rgba, 220, 38, 38, 255},
    success: {:rgba, 21, 128, 61, 255},
    warning: {:rgba, 180, 83, 9, 255},
    focus_ring: {:rgba, 59, 130, 246, 255}
  }

  @dark_colors %{
    background: {:rgba, 15, 23, 42, 255},
    surface: {:rgba, 30, 41, 59, 255},
    surface_alt: {:rgba, 51, 65, 85, 255},
    border: {:rgba, 71, 85, 105, 255},
    text: {:rgba, 248, 250, 252, 255},
    text_muted: {:rgba, 178, 190, 206, 255},
    primary: {:rgba, 37, 99, 235, 255},
    primary_text: {:rgba, 255, 255, 255, 255},
    danger: {:rgba, 220, 38, 38, 255},
    success: {:rgba, 21, 128, 61, 255},
    warning: {:rgba, 180, 83, 9, 255},
    focus_ring: {:rgba, 96, 165, 250, 255}
  }

  @doc """
  Returns the built-in high-contrast light theme.
  """
  @spec light() :: t()
  def light do
    %__MODULE__{
      mode: :light,
      colors: @light_colors,
      spacing: @default_spacing,
      typography: @default_typography,
      radii: @default_radii
    }
  end

  @doc """
  Returns the built-in high-contrast dark theme.
  """
  @spec dark() :: t()
  def dark do
    %__MODULE__{
      mode: :dark,
      colors: @dark_colors,
      spacing: @default_spacing,
      typography: @default_typography,
      radii: @default_radii
    }
  end

  @doc """
  Returns the built-in theme for `:light` or `:dark`.
  """
  @spec for_mode(mode()) :: t()
  def for_mode(:light), do: light()
  def for_mode(:dark), do: dark()

  def for_mode(other) do
    raise ArgumentError, "unsupported Vitro.Theme mode: #{inspect(other)}"
  end

  @doc """
  Deep-merges `overrides` into `theme`.

  Supports overriding `:mode`, `:colors`, `:spacing`, `:typography`, and `:radii`.
  """
  @spec merge(t(), map() | keyword()) :: t()
  def merge(%__MODULE__{} = theme, overrides) when is_list(overrides) do
    merge(theme, Map.new(overrides))
  end

  def merge(%__MODULE__{} = theme, overrides) when is_map(overrides) do
    %__MODULE__{
      mode: Map.get(overrides, :mode, theme.mode),
      colors: merge_token_map(theme.colors, Map.get(overrides, :colors)),
      spacing: merge_token_map(theme.spacing, Map.get(overrides, :spacing)),
      typography: merge_token_map(theme.typography, Map.get(overrides, :typography)),
      radii: merge_token_map(theme.radii, Map.get(overrides, :radii))
    }
  end

  @doc """
  Fetches an `{:rgba, r, g, b, a}` color token from `theme`.
  """
  @spec color(t(), atom()) :: rgba()
  def color(%__MODULE__{colors: colors}, token_key) when is_atom(token_key) do
    Map.fetch!(colors, token_key)
  end

  @doc """
  Fetches a spacing token as a float from `theme`.
  """
  @spec space(t(), atom()) :: float()
  def space(%__MODULE__{spacing: spacing}, token_key) when is_atom(token_key) do
    Map.fetch!(spacing, token_key) * 1.0
  end

  @doc """
  Fetches a typography font-size token as a float from `theme`.
  """
  @spec font_size(t(), atom()) :: float()
  def font_size(%__MODULE__{typography: typography}, token_key) when is_atom(token_key) do
    case Map.fetch(typography, token_key) do
      {:ok, val} when is_number(val) ->
        val * 1.0

      _ ->
        case typography do
          %{sizes: sizes} when is_map(sizes) -> Map.fetch!(sizes, token_key) * 1.0
          _ -> Map.fetch!(typography, token_key) * 1.0
        end
    end
  end

  @doc """
  Fetches a corner-radius token as a float from `theme`.
  """
  @spec radius(t(), atom()) :: float()
  def radius(%__MODULE__{radii: radii}, token_key) when is_atom(token_key) do
    Map.fetch!(radii, token_key) * 1.0
  end

  defp merge_token_map(base, nil), do: base
  defp merge_token_map(base, extra) when is_list(extra), do: Map.merge(base, Map.new(extra))
  defp merge_token_map(base, extra) when is_map(extra), do: Map.merge(base, extra)
end
