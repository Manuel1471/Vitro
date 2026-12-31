defmodule Vitro.Mobile.Packager do
  @moduledoc """
  Offline mobile bundle packager for Vitro applications targeting iOS and Android.

  Generates self-contained offline project/bundle layouts:

    * `:ios` — standalone `<Name>.app/` bundle with `Info.plist`
      (`LSRequiresIPhoneOS`, `UILaunchScreen`, `CFBundleURLTypes`), W^X-safe
      `erts_config.args` (`--disable-jit`), `release/` directory, and
      `libvitro_ios.a` (copied from `priv/ios/libvitro_ios.a` when present).
    * `:android` — standalone `<Name>-android/` Gradle/NDK project layout with
      `AndroidManifest.xml` (including deep-link `<intent-filter>`),
      `build.gradle`, `src/main/jniLibs/arm64-v8a/`, `src/main/assets/release/`,
      and `erts_config.args`.

  Supports `dry_run: true` to return the exact planned paths without touching
  the filesystem.
  """

  @default_output_dir "_build/vitro_mobile"
  @default_version "0.1.0"
  @supported_platforms [:ios, :android]

  # iOS forbids writable+executable (W^X) JIT memory pages outside WebKit, so
  # --disable-jit forces the BEAM into interpreter mode; tight carrier bounds
  # (+MMscs 8 +MHlmbcs 128 +MBlmbcs 128) and +sbwt none preserve battery & RAM.
  @ios_vm_args "--disable-jit +S 2:2 +SDcpu 1:1 +SDio 1 +sbwt none +sbwtdcpu none +sbwtdio none +MMscs 8 +MHlmbcs 128 +MBlmbcs 128 +MBas aobf +MEas aobf"
  @android_vm_args "+S 2:2 +SDcpu 1:1 +SDio 1 +sbwt none +sbwtdcpu none +sbwtdio none +MMscs 8 +MHlmbcs 128 +MBlmbcs 128 +MBas aobf +MEas aobf"

  defmodule Config do
    @moduledoc """
    Configuration struct for `Vitro.Mobile.Packager`.
    """

    @enforce_keys [:name, :app_module]
    defstruct [
      :name,
      :bundle_id,
      :version,
      :app_module,
      :platform,
      :output_dir,
      :min_sdk,
      :dry_run
    ]

    @type platform :: :ios | :android

    @type t :: %__MODULE__{
            name: String.t(),
            bundle_id: String.t(),
            version: String.t(),
            app_module: module(),
            platform: platform(),
            output_dir: String.t(),
            min_sdk: String.t(),
            dry_run: boolean()
          }
  end

  @typedoc "Result map returned by `build/1`."
  @type build_result :: %{
          platform: Config.platform(),
          bundle_path: String.t(),
          files: [String.t()],
          dry_run: boolean()
        }

  @doc """
  Returns tuned ERTS VM flags for offline mobile runtimes.

  For `:ios`, includes `--disable-jit` so the BEAM runs in interpreter mode in
  compliance with Apple W^X memory restrictions. Accepts `:ios`, `:android`, a
  `%Vitro.Mobile.Packager.Config{}`, or options accepted by `config!/1`.
  """
  @spec mobile_vm_args(Config.platform() | Config.t() | keyword() | map()) :: String.t()
  def mobile_vm_args(:ios), do: @ios_vm_args
  def mobile_vm_args(:android), do: @android_vm_args
  def mobile_vm_args(%Config{platform: platform}), do: mobile_vm_args(platform)
  def mobile_vm_args(opts), do: opts |> config!() |> mobile_vm_args()

  @doc """
  Validates and normalizes mobile packager options into a
  `%Vitro.Mobile.Packager.Config{}`.

  Requires `:name` and `:app_module`. Defaults `:platform` from `:os.type/0`
  (`:ios` on macOS, `:android` elsewhere), `:bundle_id` to `"dev.vitro.<slug>"`,
  `:version` to `"0.1.0"`, `:output_dir` to `"_build/vitro_mobile"`,
  `:min_sdk` to `"15.0"` (`:ios`) or `"24"` (`:android`), and `:dry_run` to
  `false`.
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
         {:ok, platform} <- normalize_platform(Map.get(opts, :platform)),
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
         {:ok, min_sdk} <- validate_min_sdk(Map.get(opts, :min_sdk), platform),
         {:ok, dry_run} <- validate_boolean(Map.get(opts, :dry_run), :dry_run, false) do
      {:ok,
       %Config{
         name: name,
         bundle_id: bundle_id,
         version: version,
         app_module: app_module,
         platform: platform,
         output_dir: output_dir,
         min_sdk: min_sdk,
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
      {:ok, cfg} ->
        cfg

      {:error, reason} ->
        raise ArgumentError, "invalid mobile packager config: #{inspect(reason)}"
    end
  end

  @doc """
  Builds (or plans, when `dry_run: true`) an offline mobile distribution bundle.
  """
  @spec build(Config.t() | keyword() | map()) :: {:ok, build_result()} | {:error, term()}
  def build(opts_or_config) do
    with {:ok, %Config{} = cfg} <- config(opts_or_config) do
      plan = plan_bundle(cfg)

      if cfg.dry_run do
        {:ok,
         %{
           platform: cfg.platform,
           bundle_path: plan.bundle_path,
           files: plan.files,
           dry_run: true
         }}
      else
        execute_plan(plan)

        {:ok,
         %{
           platform: cfg.platform,
           bundle_path: plan.bundle_path,
           files: plan.files,
           dry_run: false
         }}
      end
    end
  end

  @doc """
  Generates an iOS `Info.plist` XML document with `LSRequiresIPhoneOS`,
  `UILaunchScreen`, and `CFBundleURLTypes` deep-link scheme configuration.
  """
  @spec ios_info_plist(Config.t() | keyword() | map()) :: String.t()
  def ios_info_plist(%Config{} = cfg) do
    slug = slugify(cfg.name)
    scheme = deep_link_scheme(cfg)

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>CFBundleDevelopmentRegion</key>
      <string>en</string>
      <key>CFBundleDisplayName</key>
      <string>#{xml_escape(cfg.name)}</string>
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
      <key>LSRequiresIPhoneOS</key>
      <true/>
      <key>MinimumOSVersion</key>
      <string>#{xml_escape(cfg.min_sdk)}</string>
      <key>UILaunchScreen</key>
      <dict/>
      <key>CFBundleURLTypes</key>
      <array>
        <dict>
          <key>CFBundleTypeRole</key>
          <string>Editor</string>
          <key>CFBundleURLName</key>
          <string>#{xml_escape(cfg.bundle_id)}</string>
          <key>CFBundleURLSchemes</key>
          <array>
            <string>#{xml_escape(scheme)}</string>
          </array>
        </dict>
      </array>
    </dict>
    </plist>
    """
  end

  def ios_info_plist(opts), do: opts |> config!() |> ios_info_plist()

  @doc """
  Generates an `AndroidManifest.xml` document with launcher and deep-link
  `<intent-filter>` entries.
  """
  @spec android_manifest(Config.t() | keyword() | map()) :: String.t()
  def android_manifest(%Config{} = cfg) do
    package_name = android_package_name(cfg.bundle_id)
    scheme = deep_link_scheme(cfg)

    """
    <?xml version="1.0" encoding="utf-8"?>
    <manifest xmlns:android="http://schemas.android.com/apk/res/android"
        package="#{xml_escape(package_name)}"
        android:versionCode="1"
        android:versionName="#{xml_escape(cfg.version)}">

        <uses-sdk
            android:minSdkVersion="#{xml_escape(cfg.min_sdk)}"
            android:targetSdkVersion="35" />

        <uses-permission android:name="android.permission.INTERNET" />

        <application
            android:label="#{xml_escape(cfg.name)}"
            android:allowBackup="false"
            android:extractNativeLibs="true">
            <!-- singleTop + configChanges deliver deep links and rotations without restarting the BEAM VM -->
            <activity
                android:name=".VitroActivity"
                android:exported="true"
                android:launchMode="singleTop"
                android:configChanges="orientation|screenSize|screenLayout|keyboardHidden">
                <intent-filter>
                    <action android:name="android.intent.action.MAIN" />
                    <category android:name="android.intent.category.LAUNCHER" />
                </intent-filter>
                <intent-filter>
                    <action android:name="android.intent.action.VIEW" />
                    <category android:name="android.intent.category.DEFAULT" />
                    <category android:name="android.intent.category.BROWSABLE" />
                    <data android:scheme="#{xml_escape(scheme)}" />
                </intent-filter>
            </activity>
        </application>
    </manifest>
    """
  end

  def android_manifest(opts), do: opts |> config!() |> android_manifest()

  # --- Planning & Execution ---

  defp plan_bundle(%Config{platform: :ios} = cfg) do
    bundle_name = "#{sanitize_filename(cfg.name)}.app"
    bundle_path = Path.join(cfg.output_dir, bundle_name)
    release_dir = Path.join(bundle_path, "release")

    plist_path = Path.join(bundle_path, "Info.plist")
    vm_args_path = Path.join(bundle_path, "erts_config.args")

    writes = [
      %{path: plist_path, content: ios_info_plist(cfg), mode: 0o644},
      %{path: vm_args_path, content: erts_config_contents(cfg), mode: 0o644}
    ]

    copies =
      []
      |> maybe_add_priv_copy("ios/libvitro_ios.a", Path.join(bundle_path, "libvitro_ios.a"))

    %{
      bundle_path: bundle_path,
      dirs: [bundle_path, release_dir],
      writes: writes,
      copies: copies,
      files: Enum.map(writes, & &1.path) ++ Enum.map(copies, & &1.dest)
    }
  end

  defp plan_bundle(%Config{platform: :android} = cfg) do
    bundle_name = "#{sanitize_filename(cfg.name)}-android"
    bundle_path = Path.join(cfg.output_dir, bundle_name)
    jni_arm64_dir = Path.join([bundle_path, "src", "main", "jniLibs", "arm64-v8a"])
    jni_x86_64_dir = Path.join([bundle_path, "src", "main", "jniLibs", "x86_64"])
    assets_release_dir = Path.join([bundle_path, "src", "main", "assets", "release"])

    manifest_path = Path.join(bundle_path, "AndroidManifest.xml")
    gradle_path = Path.join(bundle_path, "build.gradle")
    vm_args_path = Path.join(bundle_path, "erts_config.args")

    writes = [
      %{path: manifest_path, content: android_manifest(cfg), mode: 0o644},
      %{path: gradle_path, content: android_build_gradle(cfg), mode: 0o644},
      %{path: vm_args_path, content: erts_config_contents(cfg), mode: 0o644}
    ]

    copies =
      []
      |> maybe_add_priv_copy(
        "android/arm64-v8a/libvitro_android.so",
        Path.join(jni_arm64_dir, "libvitro_android.so")
      )
      |> maybe_add_priv_copy(
        "android/x86_64/libvitro_android.so",
        Path.join(jni_x86_64_dir, "libvitro_android.so")
      )

    %{
      bundle_path: bundle_path,
      dirs: [bundle_path, jni_arm64_dir, assets_release_dir],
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

  defp maybe_add_priv_copy(copies, rel_priv_path, dest_path) do
    case find_priv_file(rel_priv_path) do
      nil -> copies
      src -> copies ++ [%{src: src, dest: dest_path}]
    end
  end

  defp find_priv_file(rel_path) do
    cwd_priv = Path.join([File.cwd!(), "priv", rel_path])

    if File.regular?(cwd_priv) do
      cwd_priv
    else
      case :code.priv_dir(:vitro) do
        {:error, _} ->
          nil

        priv_dir ->
          candidate = Path.join(to_string(priv_dir), rel_path)
          if File.regular?(candidate), do: candidate, else: nil
      end
    end
  end

  # --- Template Builders ---

  defp erts_config_contents(%Config{} = cfg) do
    app_mod = inspect(cfg.app_module)

    """
    # Vitro Offline Mobile ERTS Configuration (#{cfg.platform})
    # App: #{cfg.name} (#{cfg.bundle_id})
    # Module: #{app_mod}
    #{mobile_vm_args(cfg)}
    -env VITRO_BUNDLE_ID #{cfg.bundle_id}
    -env VITRO_APP_VERSION #{cfg.version}
    -env VITRO_APP_MODULE #{app_mod}
    """
  end

  defp android_build_gradle(%Config{} = cfg) do
    package_name = android_package_name(cfg.bundle_id)
    min_sdk_int = parse_android_min_sdk(cfg.min_sdk)

    """
    plugins {
        id 'com.android.application'
    }

    android {
        namespace '#{gradle_escape(package_name)}'
        compileSdk 35

        defaultConfig {
            applicationId '#{gradle_escape(package_name)}'
            minSdk #{min_sdk_int}
            targetSdk 35
            versionCode 1
            versionName '#{gradle_escape(cfg.version)}'

            ndk {
                abiFilters 'arm64-v8a', 'x86_64'
            }
        }

        sourceSets {
            main {
                manifest.srcFile 'AndroidManifest.xml'
                jniLibs.srcDirs = ['src/main/jniLibs']
                assets.srcDirs = ['src/main/assets']
            }
        }

        buildTypes {
            release {
                minifyEnabled false
            }
        }

        packagingOptions {
            jniLibs {
                useLegacyPackaging = true
            }
        }
    }
    """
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

  defp normalize_platform(nil), do: {:ok, detect_platform()}
  defp normalize_platform(platform) when platform in @supported_platforms, do: {:ok, platform}
  defp normalize_platform("ios"), do: {:ok, :ios}
  defp normalize_platform("android"), do: {:ok, :android}
  defp normalize_platform(other), do: {:error, {:unsupported_platform, other}}

  defp detect_platform do
    case :os.type() do
      {:unix, :darwin} -> :ios
      _ -> :android
    end
  end

  defp default_min_sdk(:ios), do: "15.0"
  defp default_min_sdk(:android), do: "24"

  defp validate_min_sdk(nil, platform), do: {:ok, default_min_sdk(platform)}

  defp validate_min_sdk(val, _platform) when is_integer(val) and val > 0 do
    {:ok, Integer.to_string(val)}
  end

  defp validate_min_sdk(val, platform) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: {:ok, default_min_sdk(platform)}, else: {:ok, trimmed}
  end

  defp validate_min_sdk(other, _platform), do: {:error, {:invalid_field, :min_sdk, other}}

  defp validate_string_or_default(nil, _field, default), do: {:ok, default}

  defp validate_string_or_default(val, field, default) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: {:ok, default}, else: {:ok, trimmed}
  rescue
    _ -> {:error, {:invalid_field, field, val}}
  end

  defp validate_string_or_default(val, field, _default),
    do: {:error, {:invalid_field, field, val}}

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

  defp deep_link_scheme(%Config{name: name}) do
    scheme =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")

    cond do
      scheme == "" -> "vitro"
      Regex.match?(~r/^[a-z]/, scheme) -> scheme
      true -> "vitro-#{scheme}"
    end
  end

  defp android_package_name(bundle_id) do
    segments =
      bundle_id
      |> String.downcase()
      |> String.replace("-", "_")
      |> String.split(".", trim: true)
      |> Enum.map(fn seg ->
        cleaned = String.replace(seg, ~r/[^a-z0-9_]/, "_")

        cond do
          cleaned == "" -> "app"
          Regex.match?(~r/^[a-z_]/, cleaned) -> cleaned
          true -> "app_#{cleaned}"
        end
      end)

    case segments do
      [] -> "dev.vitro.app"
      [single] -> "dev.vitro.#{single}"
      many -> Enum.join(many, ".")
    end
  end

  defp parse_android_min_sdk(min_sdk) do
    case Integer.parse(min_sdk) do
      {num, _} when num > 0 -> num
      _ -> 24
    end
  end

  defp sanitize_filename(name) do
    sanitized =
      name
      |> String.replace(~r/[\/\\:\0]+/, "-")
      |> String.replace("..", "-")
      |> String.trim()

    if sanitized in ["", ".", ".."], do: "VitroApp", else: sanitized
  end

  defp xml_escape(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  defp gradle_escape(str) do
    str
    |> String.replace("\\", "\\\\")
    |> String.replace("'", "\\'")
  end
end
