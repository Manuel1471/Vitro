defmodule Vitro.Packager do
  @moduledoc """
  Cross-platform desktop bundle packager for Vitro applications.

  Generates self-contained distribution bundles for macOS (`.app`), Linux
  (`.AppDir`), and Windows (portable directory with Per-Monitor DPI Aware v2
  manifest), with optional dry-run planning and minimal OTP application
  stripping presets.
  """

  @default_output_dir "_build/vitro_dist"
  @default_version "0.1.0"
  @supported_targets [:macos, :linux, :windows]

  @default_strip_otp_apps [
    :wx,
    :observer,
    :debugger,
    :et,
    :megaco,
    :mnesia,
    :snmp,
    :ssh,
    :tftp,
    :ftp,
    :eldap
  ]

  defmodule Config do
    @moduledoc """
    Configuration struct for `Vitro.Packager`.
    """

    @enforce_keys [:name, :app_module]
    defstruct [
      :name,
      :bundle_id,
      :version,
      :app_module,
      :target,
      :output_dir,
      :icon,
      :strip_otp_apps,
      :dry_run
    ]

    @type target :: :macos | :linux | :windows

    @type t :: %__MODULE__{
            name: String.t(),
            bundle_id: String.t(),
            version: String.t(),
            app_module: module(),
            target: target(),
            output_dir: String.t(),
            icon: String.t() | nil,
            strip_otp_apps: [atom()],
            dry_run: boolean()
          }
  end

  @typedoc "Result map returned by `build/1`."
  @type build_result :: %{
          target: Config.target(),
          bundle_path: String.t(),
          files: [String.t()],
          dry_run: boolean()
        }

  # Cap schedulers/dirty pools for single-window desktop workloads, disable
  # scheduler busy-waiting (+sbwt none) for near-zero idle CPU wakeups, and
  # bound allocator carriers (+MMscs/+MHlmbcs/+MBlmbcs + aobf) to minimize RSS.
  @desktop_vm_args "+S 2:2 +SDcpu 1:1 +SDio 1 +sbwt none +sbwtdcpu none +sbwtdio none +MMscs 16 +MHlmbcs 256 +MBlmbcs 256 +MBas aobf +MEas aobf"

  @doc """
  Returns the default list of optional OTP applications safe to exclude when
  building minimal Vitro distribution releases.
  """
  @spec default_strip_otp_apps() :: [atom()]
  def default_strip_otp_apps, do: @default_strip_otp_apps

  @doc """
  Returns tuned ERTS VM flags for lightweight desktop applications.

  Limits schedulers and dirty schedulers (`+S 2:2 +SDcpu 1:1 +SDio 1`), disables
  scheduler busy-waiting (`+sbwt none +sbwtdcpu none +sbwtdio none`), and uses
  ultra-compact allocator settings (`+MMscs 16 +MHlmbcs 256 +MBlmbcs 256 +MBas aobf
  +MEas aobf`) to substantially reduce idle CPU wakeups and OS RSS.
  """
  @spec desktop_vm_args() :: String.t()
  def desktop_vm_args, do: @desktop_vm_args

  @doc """
  Validates and normalizes packager options into a `%Vitro.Packager.Config{}`.

  Requires `:name` and `:app_module`. Defaults `:bundle_id` to
  `"dev.vitro.<slug>"`, `:version` to `"0.1.0"`, `:target` from `:os.type/0`,
  `:output_dir` to `"_build/vitro_dist"`, `:strip_otp_apps` to
  `default_strip_otp_apps/0`, and `:dry_run` to `false`.
  """
  @spec config(Config.t() | keyword() | map()) :: {:ok, Config.t()} | {:error, term()}
  def config(%Config{} = cfg) do
    cfg
    |> Map.from_struct()
    |> config()
  end

  def config(opts) when is_list(opts) do
    if Keyword.keyword?(opts) do
      opts |> Map.new() |> config()
    else
      {:error, {:invalid_options, opts}}
    end
  end

  def config(opts) when is_map(opts) do
    with {:ok, name} <- validate_name(Map.get(opts, :name)),
         {:ok, app_module} <- validate_app_module(Map.get(opts, :app_module)),
         {:ok, target} <- normalize_target(Map.get(opts, :target)),
         {:ok, version} <-
           validate_string_or_default(Map.get(opts, :version), :version, @default_version),
         {:ok, output_dir} <-
           validate_string_or_default(
             Map.get(opts, :output_dir),
             :output_dir,
             @default_output_dir
           ),
         {:ok, bundle_id} <-
           validate_string_or_default(
             Map.get(opts, :bundle_id),
             :bundle_id,
             "dev.vitro.#{slugify(name)}"
           ),
         {:ok, icon} <- validate_icon(Map.get(opts, :icon)),
         {:ok, strip_otp_apps} <- validate_strip_otp_apps(Map.get(opts, :strip_otp_apps)),
         {:ok, dry_run} <- validate_boolean(Map.get(opts, :dry_run), :dry_run, false) do
      {:ok,
       %Config{
         name: name,
         bundle_id: bundle_id,
         version: version,
         app_module: app_module,
         target: target,
         output_dir: output_dir,
         icon: icon,
         strip_otp_apps: strip_otp_apps,
         dry_run: dry_run
       }}
    end
  end

  def config(other), do: {:error, {:invalid_options, other}}

  @doc """
  Same as `config/1`, raising `ArgumentError` on invalid options.
  """
  @spec config!(Config.t() | keyword() | map()) :: Config.t()
  def config!(opts) do
    case config(opts) do
      {:ok, cfg} -> cfg
      {:error, reason} -> raise ArgumentError, "invalid packager config: #{inspect(reason)}"
    end
  end

  @doc """
  Builds (or plans, when `dry_run: true`) a platform distribution bundle.
  """
  @spec build(Config.t() | keyword() | map()) :: {:ok, build_result()} | {:error, term()}
  def build(opts_or_config) do
    with {:ok, %Config{} = cfg} <- config(opts_or_config) do
      plan = plan_bundle(cfg)

      if cfg.dry_run do
        {:ok,
         %{
           target: cfg.target,
           bundle_path: plan.bundle_path,
           files: plan.files,
           dry_run: true
         }}
      else
        execute_plan(plan)

        {:ok,
         %{
           target: cfg.target,
           bundle_path: plan.bundle_path,
           files: plan.files,
           dry_run: false
         }}
      end
    end
  end

  @doc """
  Generates an Apple `Info.plist` XML document for `config`.
  """
  @spec info_plist(Config.t() | keyword() | map()) :: String.t()
  def info_plist(%Config{} = cfg) do
    slug = slugify(cfg.name)

    icon_entry =
      if is_binary(cfg.icon) and cfg.icon != "" do
        """
          <key>CFBundleIconFile</key>
          <string>#{xml_escape(Path.basename(cfg.icon))}</string>
        """
      else
        ""
      end

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>CFBundleDevelopmentRegion</key>
      <string>en</string>
      <key>CFBundleExecutable</key>
      <string>#{xml_escape(slug)}</string>
      <key>CFBundleIdentifier</key>
      <string>#{xml_escape(cfg.bundle_id)}</string>
      <key>CFBundleInfoDictionaryVersion</key>
      <string>6.0</string>
      <key>CFBundleName</key>
      <string>#{xml_escape(cfg.name)}</string>
      <key>CFBundlePackageType</key>
      <string>APPL</string>
      <key>CFBundleShortVersionString</key>
      <string>#{xml_escape(cfg.version)}</string>
      <key>CFBundleVersion</key>
      <string>#{xml_escape(cfg.version)}</string>
    #{icon_entry}  <key>NSHighResolutionCapable</key>
      <true/>
    </dict>
    </plist>
    """
  end

  def info_plist(opts), do: opts |> config!() |> info_plist()

  @doc """
  Generates a freedesktop `.desktop` entry for `config`.
  """
  @spec desktop_entry(Config.t() | keyword() | map()) :: String.t()
  def desktop_entry(%Config{} = cfg) do
    slug = slugify(cfg.name)

    icon_name =
      if is_binary(cfg.icon) and cfg.icon != "" do
        Path.basename(cfg.icon, Path.extname(cfg.icon))
      else
        slug
      end

    """
    [Desktop Entry]
    Type=Application
    Version=1.0
    Name=#{desktop_escape(cfg.name)}
    Comment=#{desktop_escape(cfg.name)} Vitro Application
    Exec=#{slug}
    Icon=#{icon_name}
    Terminal=false
    Categories=Utility;
    X-Vitro-Bundle-Id=#{desktop_escape(cfg.bundle_id)}
    X-Vitro-App-Version=#{desktop_escape(cfg.version)}
    """
  end

  def desktop_entry(opts), do: opts |> config!() |> desktop_entry()

  @doc """
  Generates a Windows application manifest XML with Per-Monitor DPI Aware v2
  enabled.
  """
  @spec windows_manifest(Config.t() | keyword() | map()) :: String.t()
  def windows_manifest(%Config{} = cfg) do
    win_version = normalize_windows_version(cfg.version)

    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0" xmlns:asmv3="urn:schemas-microsoft-com:asm.v3">
      <assemblyIdentity
        version="#{xml_escape(win_version)}"
        processorArchitecture="*"
        name="#{xml_escape(cfg.bundle_id)}"
        type="win32"/>
      <description>#{xml_escape(cfg.name)}</description>
      <asmv3:application>
        <asmv3:windowsSettings>
          <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
          <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
        </asmv3:windowsSettings>
      </asmv3:application>
    </assembly>
    """
  end

  def windows_manifest(opts), do: opts |> config!() |> windows_manifest()

  # --- Planning & Execution ---

  # Separate pure bundle planning from filesystem writes so `dry_run: true`
  # inspects the exact target layout without side effects.
  defp plan_bundle(%Config{target: :macos} = cfg) do
    slug = slugify(cfg.name)
    bundle_name = "#{sanitize_filename(cfg.name)}.app"
    bundle_path = Path.join(cfg.output_dir, bundle_name)
    contents_dir = Path.join(bundle_path, "Contents")
    macos_dir = Path.join(contents_dir, "MacOS")
    resources_dir = Path.join(contents_dir, "Resources")

    plist_path = Path.join(contents_dir, "Info.plist")
    launcher_path = Path.join(macos_dir, slug)

    writes = [
      %{path: plist_path, content: info_plist(cfg), mode: 0o644},
      %{path: launcher_path, content: macos_launcher_script(cfg, slug), mode: 0o755}
    ]

    copies =
      []
      |> maybe_add_priv_copy("vitro_macos_host", resources_dir)
      |> maybe_add_priv_copy("vitro_macos_nif.so", resources_dir)
      |> maybe_add_icon_copy(cfg.icon, resources_dir)

    %{
      bundle_path: bundle_path,
      dirs: [macos_dir, resources_dir],
      writes: writes,
      copies: copies,
      files: Enum.map(writes, & &1.path) ++ Enum.map(copies, & &1.dest)
    }
  end

  defp plan_bundle(%Config{target: :linux} = cfg) do
    slug = slugify(cfg.name)
    bundle_name = "#{sanitize_filename(cfg.name)}.AppDir"
    bundle_path = Path.join(cfg.output_dir, bundle_name)
    usr_bin_dir = Path.join([bundle_path, "usr", "bin"])
    usr_lib_dir = Path.join([bundle_path, "usr", "lib"])

    apprun_path = Path.join(bundle_path, "AppRun")
    desktop_path = Path.join(bundle_path, "#{slug}.desktop")
    bin_launcher_path = Path.join(usr_bin_dir, slug)

    writes = [
      %{path: apprun_path, content: linux_apprun_script(cfg, slug), mode: 0o755},
      %{path: desktop_path, content: desktop_entry(cfg), mode: 0o644},
      %{path: bin_launcher_path, content: linux_bin_script(cfg, slug), mode: 0o755}
    ]

    copies =
      []
      |> maybe_add_priv_copy("vitro_linux_host", usr_bin_dir)
      |> maybe_add_priv_copy("vitro_linux_nif.so", usr_lib_dir)
      |> maybe_add_icon_copy(cfg.icon, bundle_path)

    %{
      bundle_path: bundle_path,
      dirs: [usr_bin_dir, usr_lib_dir],
      writes: writes,
      copies: copies,
      files: Enum.map(writes, & &1.path) ++ Enum.map(copies, & &1.dest)
    }
  end

  defp plan_bundle(%Config{target: :windows} = cfg) do
    slug = slugify(cfg.name)
    bundle_name = "#{sanitize_filename(cfg.name)}-windows"
    bundle_path = Path.join(cfg.output_dir, bundle_name)
    priv_dir = Path.join(bundle_path, "priv")

    bat_path = Path.join(bundle_path, "#{slug}.bat")
    manifest_path = Path.join(bundle_path, "manifest.xml")

    writes = [
      %{path: bat_path, content: windows_bat_script(cfg, slug), mode: 0o644},
      %{path: manifest_path, content: windows_manifest(cfg), mode: 0o644}
    ]

    copies =
      []
      |> maybe_add_priv_copy("vitro_windows_host.exe", priv_dir)
      |> maybe_add_priv_copy("vitro_windows_nif.dll", priv_dir)
      |> maybe_add_icon_copy(cfg.icon, priv_dir)

    %{
      bundle_path: bundle_path,
      dirs: [priv_dir],
      writes: writes,
      copies: copies,
      files: Enum.map(writes, & &1.path) ++ Enum.map(copies, & &1.dest)
    }
  end

  defp execute_plan(plan) do
    Enum.each(plan.dirs, &File.mkdir_p!/1)

    Enum.each(plan.writes, fn %{path: path, content: content, mode: mode} ->
      path |> Path.dirname() |> File.mkdir_p!()
      File.write!(path, content)
      File.chmod!(path, mode)
    end)

    Enum.each(plan.copies, fn %{src: src, dest: dest} ->
      dest |> Path.dirname() |> File.mkdir_p!()
      File.cp!(src, dest)
      %{mode: mode} = File.stat!(src)
      File.chmod!(dest, mode)
    end)
  end

  defp maybe_add_priv_copy(copies, filename, dest_dir) do
    case find_priv_file(filename) do
      nil -> copies
      src -> copies ++ [%{src: src, dest: Path.join(dest_dir, filename)}]
    end
  end

  defp maybe_add_icon_copy(copies, nil, _dest_dir), do: copies

  defp maybe_add_icon_copy(copies, icon_path, dest_dir) when is_binary(icon_path) do
    if File.regular?(icon_path) do
      copies ++ [%{src: icon_path, dest: Path.join(dest_dir, Path.basename(icon_path))}]
    else
      copies
    end
  end

  defp find_priv_file(filename) do
    cwd_priv = Path.join([File.cwd!(), "priv", filename])

    if File.regular?(cwd_priv) do
      cwd_priv
    else
      case :code.priv_dir(:vitro) do
        {:error, _} ->
          nil

        priv_dir ->
          candidate = Path.join(to_string(priv_dir), filename)
          if File.regular?(candidate), do: candidate, else: nil
      end
    end
  end

  # --- Launcher Scripts ---

  defp macos_launcher_script(%Config{} = cfg, slug) do
    app_mod = inspect(cfg.app_module)
    stripped = Enum.map_join(cfg.strip_otp_apps, ",", &Atom.to_string/1)

    """
    #!/usr/bin/env sh
    set -eu

    SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
    CONTENTS_DIR="$(dirname "$SCRIPT_DIR")"
    RESOURCES_DIR="$CONTENTS_DIR/Resources"

    export ERL_FLAGS="${ERL_FLAGS:-#{desktop_vm_args()}}"
    export VITRO_BUNDLE_ID="#{shell_escape(cfg.bundle_id)}"
    export VITRO_APP_VERSION="#{shell_escape(cfg.version)}"
    export VITRO_APP_MODULE="#{shell_escape(app_mod)}"
    export VITRO_STRIP_OTP_APPS="#{shell_escape(stripped)}"
    export VITRO_HOST_BIN="$RESOURCES_DIR/vitro_macos_host"
    export VITRO_NIF_PATH="$RESOURCES_DIR/vitro_macos_nif"

    if [ -x "$RESOURCES_DIR/rel/bin/#{slug}" ]; then
      exec "$RESOURCES_DIR/rel/bin/#{slug}" start "$@"
    fi

    exec elixir -e "Application.ensure_all_started(:vitro); Vitro.Runtime.start_link(app: #{app_mod})" "$@"
    """
  end

  defp linux_apprun_script(%Config{} = cfg, slug) do
    app_mod = inspect(cfg.app_module)
    stripped = Enum.map_join(cfg.strip_otp_apps, ",", &Atom.to_string/1)

    """
    #!/usr/bin/env sh
    set -eu

    HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
    export ERL_FLAGS="${ERL_FLAGS:-#{desktop_vm_args()}}"
    export APPDIR="$HERE"
    export PATH="$HERE/usr/bin:$PATH"
    export LD_LIBRARY_PATH="$HERE/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export ERL_FLAGS="${ERL_FLAGS:-#{desktop_vm_args()}}"
    export VITRO_BUNDLE_ID="#{shell_escape(cfg.bundle_id)}"
    export VITRO_APP_VERSION="#{shell_escape(cfg.version)}"
    export VITRO_APP_MODULE="#{shell_escape(app_mod)}"
    export VITRO_STRIP_OTP_APPS="#{shell_escape(stripped)}"

    exec "$HERE/usr/bin/#{slug}" "$@"
    """
  end

  defp linux_bin_script(%Config{} = cfg, slug) do
    app_mod = inspect(cfg.app_module)

    """
    #!/usr/bin/env sh
    set -eu

    BIN_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
    APP_ROOT="$(dirname "$(dirname "$BIN_DIR")")"

    export ERL_FLAGS="${ERL_FLAGS:-#{desktop_vm_args()}}"

    if [ -x "$APP_ROOT/usr/lib/rel/bin/#{slug}" ]; then
      exec "$APP_ROOT/usr/lib/rel/bin/#{slug}" start "$@"
    fi

    exec elixir -e "Application.ensure_all_started(:vitro); Vitro.Runtime.start_link(app: #{app_mod})" "$@"
    """
  end

  defp windows_bat_script(%Config{} = cfg, slug) do
    app_mod = inspect(cfg.app_module)
    stripped = Enum.map_join(cfg.strip_otp_apps, ",", &Atom.to_string/1)

    """
    @echo off
    setlocal

    set "SCRIPT_DIR=%~dp0"
    if not defined ERL_FLAGS set "ERL_FLAGS=#{desktop_vm_args()}"
    set "VITRO_BUNDLE_ID=#{cfg.bundle_id}"
    set "VITRO_APP_VERSION=#{cfg.version}"
    set "VITRO_APP_MODULE=#{app_mod}"
    set "VITRO_STRIP_OTP_APPS=#{stripped}"
    set "VITRO_HOST_BIN=%SCRIPT_DIR%priv\\vitro_windows_host.exe"
    set "VITRO_NIF_PATH=%SCRIPT_DIR%priv\\vitro_windows_nif"

    if exist "%SCRIPT_DIR%rel\\bin\\#{slug}.bat" (
      call "%SCRIPT_DIR%rel\\bin\\#{slug}.bat" start %*
      exit /b %ERRORLEVEL%
    )

    elixir -e "Application.ensure_all_started(:vitro); Vitro.Runtime.start_link(app: #{app_mod})" %*
    """
    |> String.replace("\n", "\r\n")
  end

  # --- Validation & Normalization Helpers ---

  defp validate_name(name) when is_binary(name) do
    trimmed = String.trim(name)

    if trimmed == "" do
      {:error, {:missing_required_field, :name}}
    else
      {:ok, trimmed}
    end
  end

  defp validate_name(nil), do: {:error, {:missing_required_field, :name}}
  defp validate_name(other), do: {:error, {:invalid_field, :name, other}}

  defp validate_app_module(nil), do: {:error, {:missing_required_field, :app_module}}

  defp validate_app_module(mod) when is_atom(mod) do
    if mod in [true, false] do
      {:error, {:invalid_field, :app_module, mod}}
    else
      {:ok, mod}
    end
  end

  defp validate_app_module(mod) when is_binary(mod) do
    trimmed = String.trim(mod)

    if trimmed == "" do
      {:error, {:missing_required_field, :app_module}}
    else
      parsed =
        trimmed
        |> String.trim_leading("Elixir.")
        |> String.split(".", trim: true)
        |> Module.concat()

      {:ok, parsed}
    end
  end

  defp validate_app_module(other), do: {:error, {:invalid_field, :app_module, other}}

  defp normalize_target(nil), do: {:ok, detect_target()}
  defp normalize_target(target) when target in @supported_targets, do: {:ok, target}
  defp normalize_target("macos"), do: {:ok, :macos}
  defp normalize_target("linux"), do: {:ok, :linux}
  defp normalize_target("windows"), do: {:ok, :windows}
  defp normalize_target(other), do: {:error, {:unsupported_target, other}}

  defp detect_target do
    case :os.type() do
      {:unix, :darwin} -> :macos
      {:unix, _} -> :linux
      {:win32, _} -> :windows
    end
  end

  defp validate_string_or_default(nil, _field, default), do: {:ok, default}

  defp validate_string_or_default(val, field, default) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: {:ok, default}, else: {:ok, trimmed}
  rescue
    _ -> {:error, {:invalid_field, field, val}}
  end

  defp validate_string_or_default(val, field, _default),
    do: {:error, {:invalid_field, field, val}}

  defp validate_icon(nil), do: {:ok, nil}
  defp validate_icon(""), do: {:ok, nil}
  defp validate_icon(path) when is_binary(path), do: {:ok, path}
  defp validate_icon(other), do: {:error, {:invalid_field, :icon, other}}

  defp validate_strip_otp_apps(nil), do: {:ok, default_strip_otp_apps()}

  defp validate_strip_otp_apps(apps) when is_list(apps) do
    if Enum.all?(apps, &is_atom/1) do
      {:ok, apps}
    else
      {:error, {:invalid_field, :strip_otp_apps, apps}}
    end
  end

  defp validate_strip_otp_apps(other), do: {:error, {:invalid_field, :strip_otp_apps, other}}

  defp validate_boolean(nil, _field, default), do: {:ok, default}
  defp validate_boolean(val, _field, _default) when is_boolean(val), do: {:ok, val}
  defp validate_boolean(other, field, _default), do: {:error, {:invalid_field, field, other}}

  defp slugify(name) do
    slug =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")

    if slug == "", do: "vitro-app", else: slug
  end

  defp sanitize_filename(name) do
    sanitized =
      name
      |> String.replace(~r/[\/\\:\0]+/, "-")
      |> String.replace("..", "-")
      |> String.trim()

    if sanitized in ["", ".", ".."], do: "VitroApp", else: sanitized
  end

  defp normalize_windows_version(version) do
    parts =
      version
      |> String.split(~r/[^0-9]+/, trim: true)
      |> Enum.take(4)

    padded = parts ++ List.duplicate("0", max(0, 4 - length(parts)))
    Enum.join(padded, ".")
  end

  defp xml_escape(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  defp desktop_escape(str) do
    String.replace(str, ["\r", "\n"], " ")
  end

  defp shell_escape(str) do
    str
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
    |> String.replace("$", "\\$")
    |> String.replace("`", "\\`")
  end
end
