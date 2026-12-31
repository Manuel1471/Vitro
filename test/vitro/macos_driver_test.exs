defmodule Vitro.MacOSDriverTest do
  use ExUnit.Case, async: true

  @moduletag :macos

  alias Vitro.Driver.MacOS
  alias Vitro.Protocol
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  describe "native host binary" do
    test "priv/vitro_macos_host exists, is executable, and responds to --version" do
      host_path = Path.join(:code.priv_dir(:vitro) |> to_string(), "vitro_macos_host")
      assert File.exists?(host_path)

      assert {"vitro_macos_host 1\n", 0} = System.cmd(host_path, ["--version"])
    end
  end

  describe "Vitro.Driver.MacOS in headless launch_host: false mode" do
    test "measures text via CoreText + Cache, manages subscribers, and returns :host_not_running on apply_batch" do
      cache_name = :"macos_driver_cache_#{System.unique_integer([:positive])}"
      {:ok, _} = start_supervised({Cache, name: cache_name, measurer: Vitro.Driver.MacOS.NIF})
      {:ok, driver} = start_supervised({MacOS, launch_host: false, text_cache: cache_name})

      # apply_batch without host returns {:error, :host_not_running}
      batch = Protocol.encode_batch!([{:create_node, 1, :window}, {:commit_batch, 1}])
      assert {:error, :host_not_running} = MacOS.apply_batch(driver, batch)

      # measure_text uses TextMetrics.Cache backed by CoreText NIF
      queries = [Query.new(text: "macOS Driver", font_size: 16.0)]
      assert {:ok, [%Result{} = r1]} = MacOS.measure_text(driver, queries)
      assert r1.width > 0.0
      assert r1.height > 0.0
      assert Cache.stats(cache_name).misses == 1

      assert {:ok, [^r1]} = MacOS.measure_text(driver, queries)
      assert Cache.stats(cache_name).hits == 1

      # subscribe, unsubscribe, and :DOWN monitor cleanup
      assert :ok = MacOS.subscribe(driver, self())

      parent = self()

      temp_sub =
        spawn(fn ->
          send(parent, {:sub_ready, self()})

          receive do
            :stop -> :ok
          end
        end)

      assert_receive {:sub_ready, ^temp_sub}
      assert :ok = MacOS.subscribe(driver, temp_sub)

      ref = Process.monitor(temp_sub)
      send(temp_sub, :stop)
      assert_receive {:DOWN, ^ref, :process, ^temp_sub, :normal}

      assert :ok = MacOS.unsubscribe(driver, self())
      assert Process.alive?(driver)

      # Direct CoreText NIF measurement without :text_cache
      {:ok, direct_driver} = start_supervised({MacOS, launch_host: false}, id: :direct_macos)
      assert {:ok, [%Result{} = direct_res]} = MacOS.measure_text(direct_driver, queries)
      assert direct_res == r1
    end
  end
end
