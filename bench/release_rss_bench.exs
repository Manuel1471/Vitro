defmodule Vitro.Bench.ReleaseRss do
  @moduledoc false

  @mb 1_048_576.0
  @kb 1_024.0
  @iterations 3

  def run do
    root = Path.expand("..", __DIR__)
    showcase_path = Path.join(root, "examples/vitro_showcase.exs")
    unique = System.unique_integer([:positive])
    tmp_dir = Path.join(System.tmp_dir!(), "vitro_release_bench_#{unique}")
    build_path = Path.join(tmp_dir, "build_prod")
    release_dir = Path.join(tmp_dir, "release")
    probe_path = Path.join(tmp_dir, "boot_probe.exs")
    tuned_flags = Vitro.Packager.desktop_vm_args()

    File.mkdir_p!(tmp_dir)

    try do
      IO.puts("\n=== Vitro Desktop ERTS Tuning: 3-Mode RSS & Cold-Start Benchmark ===")
      IO.puts("Elixir #{System.version()} | OTP #{:erlang.system_info(:otp_release)}")
      IO.puts("Target app: VitroShowcaseApp + Vitro.Runtime + Driver.Memory + TextMetrics.Cache")
      IO.puts("Desktop ERTS flags: #{tuned_flags}\n")

      write_probe_script(probe_path)

      {release_build_ms, release_bin} = build_prod_release(root, build_path, release_dir)
      IO.puts("Clean MIX_ENV=prod mix release built in #{fmt(release_build_ms, 1)} ms")
      IO.puts("Running #{@iterations} cold-start iterations per mode (+ 1 warmup)...\n")

      # Warmup once per mode so OS filesystem cache is comparable
      _ = run_dev_probe(root, probe_path, showcase_path, Path.join(tmp_dir, "w_dev.dets"))

      _ =
        run_prod_probe(
          root,
          release_bin,
          probe_path,
          showcase_path,
          Path.join(tmp_dir, "w_prod.dets")
        )

      _ =
        run_tuned_prod_probe(
          root,
          release_bin,
          probe_path,
          showcase_path,
          Path.join(tmp_dir, "w_tuned.dets"),
          tuned_flags
        )

      dev_runs =
        for i <- 1..@iterations do
          dets = Path.join(tmp_dir, "dev_#{i}.dets")
          run_dev_probe(root, probe_path, showcase_path, dets)
        end

      prod_runs =
        for i <- 1..@iterations do
          dets = Path.join(tmp_dir, "prod_#{i}.dets")
          run_prod_probe(root, release_bin, probe_path, showcase_path, dets)
        end

      tuned_runs =
        for i <- 1..@iterations do
          dets = Path.join(tmp_dir, "tuned_#{i}.dets")
          run_tuned_prod_probe(root, release_bin, probe_path, showcase_path, dets, tuned_flags)
        end

      dev_summary = summarize(dev_runs)
      prod_summary = summarize(prod_runs)
      tuned_summary = summarize(tuned_runs)

      print_comparison_table(dev_summary, prod_summary, tuned_summary, release_build_ms)
    after
      File.rm_rf!(tmp_dir)
    end
  end

  defp build_prod_release(root, build_path, release_dir) do
    t0 = System.monotonic_time(:microsecond)

    {output, status} =
      System.cmd(
        "mix",
        ["release", "--overwrite", "--path", release_dir],
        cd: root,
        env: [{"MIX_ENV", "prod"}, {"MIX_BUILD_PATH", build_path}],
        stderr_to_stdout: true
      )

    t1 = System.monotonic_time(:microsecond)

    if status != 0 do
      raise "MIX_ENV=prod mix release failed (exit #{status}):\n#{output}"
    end

    release_bin = Path.join(release_dir, "bin/vitro")

    unless File.exists?(release_bin) do
      raise "Expected release binary at #{release_bin}, not found"
    end

    {(t1 - t0) / 1_000.0, release_bin}
  end

  defp run_prod_probe(root, release_bin, probe_path, showcase_path, dets_path, extra_env \\ []) do
    eval_expr = "Code.eval_file(#{inspect(probe_path)})"

    env =
      [
        {~c"VITRO_SHOWCASE_PATH", String.to_charlist(showcase_path)},
        {~c"VITRO_DETS_PATH", String.to_charlist(dets_path)}
      ] ++ extra_env

    try do
      run_port_probe(release_bin, ["eval", eval_expr], root, env)
    after
      File.rm(dets_path)
    end
  end

  defp run_tuned_prod_probe(root, release_bin, probe_path, showcase_path, dets_path, tuned_flags) do
    extra_env = [
      {~c"ERL_FLAGS", String.to_charlist(tuned_flags)}
    ]

    run_prod_probe(root, release_bin, probe_path, showcase_path, dets_path, extra_env)
  end

  defp run_dev_probe(root, probe_path, showcase_path, dets_path) do
    mix_exe = System.find_executable("mix") || raise "mix executable not found in PATH"

    env = [
      {~c"MIX_ENV", ~c"dev"},
      {~c"VITRO_SHOWCASE_PATH", String.to_charlist(showcase_path)},
      {~c"VITRO_DETS_PATH", String.to_charlist(dets_path)}
    ]

    try do
      run_port_probe(mix_exe, ["run", probe_path], root, env)
    after
      File.rm(dets_path)
    end
  end

  defp run_port_probe(executable, args, cd, env) do
    t0 = System.monotonic_time(:microsecond)

    port =
      Port.open({:spawn_executable, String.to_charlist(executable)}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:cd, String.to_charlist(cd)},
        {:args, Enum.map(args, &String.to_charlist/1)},
        {:env, env}
      ])

    {output, t_ready, exit_status} = collect_port_output(port, "", nil)
    t_exit = System.monotonic_time(:microsecond)

    if exit_status != 0 do
      raise "Probe #{executable} #{Enum.join(args, " ")} failed (exit #{exit_status}):\n#{output}"
    end

    metrics = parse_metrics!(output)

    cold_start_ms =
      case t_ready do
        nil -> (t_exit - t0) / 1_000.0
        ts -> (ts - t0) / 1_000.0
      end

    metrics
    |> Map.put(:cold_start_ms, cold_start_ms)
    |> Map.put(:wall_exit_ms, (t_exit - t0) / 1_000.0)
  end

  defp collect_port_output(port, acc, t_ready) do
    receive do
      {^port, {:data, chunk}} ->
        new_acc = acc <> chunk

        new_t_ready =
          if is_nil(t_ready) and String.contains?(new_acc, "VITRO_PROBE|") do
            System.monotonic_time(:microsecond)
          else
            t_ready
          end

        collect_port_output(port, new_acc, new_t_ready)

      {^port, {:exit_status, status}} ->
        {acc, t_ready, status}
    after
      30_000 ->
        Port.close(port)
        raise "Timed out waiting for probe process (partial output:\n#{acc})"
    end
  end

  defp parse_metrics!(output) do
    line =
      output
      |> String.split("\n", trim: true)
      |> Enum.find(&String.starts_with?(&1, "VITRO_PROBE|"))

    if is_nil(line) do
      raise "Missing VITRO_PROBE line in output:\n#{output}"
    end

    fields =
      line
      |> String.trim_leading("VITRO_PROBE|")
      |> String.split("|")
      |> Map.new(fn kv ->
        [k, v] = String.split(kv, "=", parts: 2)
        {k, v}
      end)

    %{
      rss_mb: String.to_integer(fields["rss_kb"]) / @kb,
      beam_total_mb: String.to_integer(fields["mem_total"]) / @mb,
      beam_procs_mb: String.to_integer(fields["mem_processes"]) / @mb,
      beam_binary_mb: String.to_integer(fields["mem_binary"]) / @mb,
      beam_ets_mb: String.to_integer(fields["mem_ets"]) / @mb,
      beam_code_mb: String.to_integer(fields["mem_code"]) / @mb,
      procs: String.to_integer(fields["procs"]),
      schedulers: String.to_integer(fields["schedulers"]),
      dirty_cpu: String.to_integer(fields["dirty_cpu"]),
      dirty_io: String.to_integer(fields["dirty_io"]),
      ets_tables: String.to_integer(fields["ets"]),
      nodes: String.to_integer(fields["nodes"]),
      in_vm_ms: String.to_float(fields["in_vm_ms"])
    }
  end

  defp summarize(runs) do
    %{
      rss_mb: median(Enum.map(runs, & &1.rss_mb)),
      beam_total_mb: median(Enum.map(runs, & &1.beam_total_mb)),
      beam_procs_mb: median(Enum.map(runs, & &1.beam_procs_mb)),
      beam_binary_mb: median(Enum.map(runs, & &1.beam_binary_mb)),
      beam_ets_mb: median(Enum.map(runs, & &1.beam_ets_mb)),
      beam_code_mb: median(Enum.map(runs, & &1.beam_code_mb)),
      procs: round(median(Enum.map(runs, &(&1.procs * 1.0)))),
      schedulers: round(median(Enum.map(runs, &(&1.schedulers * 1.0)))),
      dirty_cpu: round(median(Enum.map(runs, &(&1.dirty_cpu * 1.0)))),
      dirty_io: round(median(Enum.map(runs, &(&1.dirty_io * 1.0)))),
      ets_tables: round(median(Enum.map(runs, &(&1.ets_tables * 1.0)))),
      nodes: round(median(Enum.map(runs, &(&1.nodes * 1.0)))),
      cold_start_ms: median(Enum.map(runs, & &1.cold_start_ms)),
      wall_exit_ms: median(Enum.map(runs, & &1.wall_exit_ms)),
      in_vm_ms: median(Enum.map(runs, & &1.in_vm_ms))
    }
  end

  defp median(values) do
    sorted = Enum.sort(values)
    len = length(sorted)
    mid = div(len, 2)

    if rem(len, 2) == 1 do
      Enum.at(sorted, mid)
    else
      (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2.0
    end
  end

  defp print_comparison_table(dev, prod, tuned, release_build_ms) do
    IO.puts(
      "| Metric | Dev (`mix run`) | Prod Release (default ERTS) | Prod Release (Tuned ERTS) | Tuned vs Dev | Tuned vs Prod Default |"
    )

    IO.puts("| --- | ---: | ---: | ---: | ---: | ---: |")

    print_mb_row("OS RSS (`ps -o rss=`)", dev.rss_mb, prod.rss_mb, tuned.rss_mb, true)

    print_mb_row(
      "BEAM Total (`:erlang.memory(:total)`)",
      dev.beam_total_mb,
      prod.beam_total_mb,
      tuned.beam_total_mb,
      true
    )

    print_mb_row("BEAM Code (`:code`)", dev.beam_code_mb, prod.beam_code_mb, tuned.beam_code_mb)

    print_mb_row(
      "BEAM Processes (`:processes`)",
      dev.beam_procs_mb,
      prod.beam_procs_mb,
      tuned.beam_procs_mb
    )

    print_mb_row("BEAM ETS (`:ets`)", dev.beam_ets_mb, prod.beam_ets_mb, tuned.beam_ets_mb)

    print_mb_row(
      "BEAM Binary (`:binary`)",
      dev.beam_binary_mb,
      prod.beam_binary_mb,
      tuned.beam_binary_mb
    )

    IO.puts(
      "| Active Processes | #{dev.procs} | #{prod.procs} | #{tuned.procs} | #{signed_int(tuned.procs - dev.procs)} | #{signed_int(tuned.procs - prod.procs)} |"
    )

    IO.puts(
      "| Schedulers (normal / dirty_cpu / dirty_io) | #{dev.schedulers}/#{dev.dirty_cpu}/#{dev.dirty_io} | #{prod.schedulers}/#{prod.dirty_cpu}/#{prod.dirty_io} | #{tuned.schedulers}/#{tuned.dirty_cpu}/#{tuned.dirty_io} | #{signed_int(tuned.schedulers - dev.schedulers)}/#{signed_int(tuned.dirty_cpu - dev.dirty_cpu)}/#{signed_int(tuned.dirty_io - dev.dirty_io)} | #{signed_int(tuned.schedulers - prod.schedulers)}/#{signed_int(tuned.dirty_cpu - prod.dirty_cpu)}/#{signed_int(tuned.dirty_io - prod.dirty_io)} |"
    )

    IO.puts(
      "| ETS Tables | #{dev.ets_tables} | #{prod.ets_tables} | #{tuned.ets_tables} | #{signed_int(tuned.ets_tables - dev.ets_tables)} | #{signed_int(tuned.ets_tables - prod.ets_tables)} |"
    )

    IO.puts(
      "| Mounted UI Nodes (`VitroShowcaseApp`) | #{dev.nodes} | #{prod.nodes} | #{tuned.nodes} | #{signed_int(tuned.nodes - dev.nodes)} | #{signed_int(tuned.nodes - prod.nodes)} |"
    )

    print_ms_row(
      "Cold-Start (spawn -> first frame)",
      dev.cold_start_ms,
      prod.cold_start_ms,
      tuned.cold_start_ms,
      true
    )

    print_ms_row(
      "In-VM App Mount (`Cache`+`Memory`+`Runtime`+`VitroShowcaseApp`)",
      dev.in_vm_ms,
      prod.in_vm_ms,
      tuned.in_vm_ms
    )

    print_ms_row(
      "End-to-End Wall Clock (spawn -> exit)",
      dev.wall_exit_ms,
      prod.wall_exit_ms,
      tuned.wall_exit_ms
    )

    rss_saved_vs_dev_mb = dev.rss_mb - tuned.rss_mb
    rss_saved_vs_dev_pct = pct_reduction(tuned.rss_mb, dev.rss_mb)
    rss_saved_vs_prod_mb = prod.rss_mb - tuned.rss_mb
    rss_saved_vs_prod_pct = pct_reduction(tuned.rss_mb, prod.rss_mb)

    beam_saved_vs_dev_mb = dev.beam_total_mb - tuned.beam_total_mb
    beam_saved_vs_dev_pct = pct_reduction(tuned.beam_total_mb, dev.beam_total_mb)
    beam_saved_vs_prod_mb = prod.beam_total_mb - tuned.beam_total_mb
    beam_saved_vs_prod_pct = pct_reduction(tuned.beam_total_mb, prod.beam_total_mb)

    IO.puts("\n=== Exact Savings Summary (Prod Release Tuned ERTS) ===")

    IO.puts(
      "- OS RSS vs Dev (`mix run`): #{fmt(dev.rss_mb, 2)} MB -> #{fmt(tuned.rss_mb, 2)} MB (saved #{fmt(rss_saved_vs_dev_mb, 2)} MB / #{fmt(rss_saved_vs_dev_pct, 1)}%)"
    )

    IO.puts(
      "- OS RSS vs Prod Release (default ERTS): #{fmt(prod.rss_mb, 2)} MB -> #{fmt(tuned.rss_mb, 2)} MB (saved #{fmt(rss_saved_vs_prod_mb, 2)} MB / #{fmt(rss_saved_vs_prod_pct, 1)}%)"
    )

    IO.puts(
      "- BEAM Total vs Dev (`mix run`): #{fmt(dev.beam_total_mb, 2)} MB -> #{fmt(tuned.beam_total_mb, 2)} MB (saved #{fmt(beam_saved_vs_dev_mb, 2)} MB / #{fmt(beam_saved_vs_dev_pct, 1)}%)"
    )

    IO.puts(
      "- BEAM Total vs Prod Release (default ERTS): #{fmt(prod.beam_total_mb, 2)} MB -> #{fmt(tuned.beam_total_mb, 2)} MB (saved #{fmt(beam_saved_vs_prod_mb, 2)} MB / #{fmt(beam_saved_vs_prod_pct, 1)}%)"
    )

    IO.puts(
      "- Cold-Start: #{fmt(dev.cold_start_ms, 1)} ms (Dev) | #{fmt(prod.cold_start_ms, 1)} ms (Prod default) | #{fmt(tuned.cold_start_ms, 1)} ms (Prod tuned)"
    )

    IO.puts("- Clean `MIX_ENV=prod mix release` build time: #{fmt(release_build_ms, 1)} ms\n")
  end

  defp print_mb_row(label, dev_val, prod_val, tuned_val, include_pct? \\ false) do
    vs_dev = delta_str(tuned_val, dev_val, "MB", 2, include_pct?)
    vs_prod = delta_str(tuned_val, prod_val, "MB", 2, include_pct?)

    IO.puts(
      "| #{label} | #{fmt(dev_val, 2)} MB | #{fmt(prod_val, 2)} MB | #{fmt(tuned_val, 2)} MB | #{vs_dev} | #{vs_prod} |"
    )
  end

  defp print_ms_row(label, dev_val, prod_val, tuned_val, include_pct? \\ false) do
    vs_dev = delta_str(tuned_val, dev_val, "ms", 1, include_pct?)
    vs_prod = delta_str(tuned_val, prod_val, "ms", 1, include_pct?)

    IO.puts(
      "| #{label} | #{fmt(dev_val, 1)} ms | #{fmt(prod_val, 1)} ms | #{fmt(tuned_val, 1)} ms | #{vs_dev} | #{vs_prod} |"
    )
  end

  defp delta_str(val, baseline, unit, decimals, true) do
    diff = val - baseline
    pct = pct_change(val, baseline)
    "#{signed_fmt(diff, decimals)} #{unit} (#{signed_fmt(pct, 1)}%)"
  end

  defp delta_str(val, baseline, unit, decimals, false) do
    diff = val - baseline
    "#{signed_fmt(diff, decimals)} #{unit}"
  end

  defp pct_change(val, baseline) when baseline > 0, do: (val - baseline) / baseline * 100.0
  defp pct_change(_val, _baseline), do: 0.0

  defp pct_reduction(val, baseline) when baseline > 0, do: (baseline - val) / baseline * 100.0
  defp pct_reduction(_val, _baseline), do: 0.0

  defp fmt(val, decimals) when is_float(val), do: :erlang.float_to_binary(val, decimals: decimals)

  defp signed_fmt(val, decimals) when val >= 0.0, do: "+" <> fmt(val, decimals)
  defp signed_fmt(val, decimals), do: fmt(val, decimals)

  defp signed_int(val) when val >= 0, do: "+#{val}"
  defp signed_int(val), do: Integer.to_string(val)

  defp write_probe_script(path) do
    script = ~S"""
    {:ok, _} = Application.ensure_all_started(:vitro)

    showcase_path = System.fetch_env!("VITRO_SHOWCASE_PATH")
    dets_path = System.fetch_env!("VITRO_DETS_PATH")

    unless Code.ensure_loaded?(VitroShowcaseApp) do
      Code.require_file(showcase_path)
    end

    t_vm0 = System.monotonic_time(:microsecond)

    {:ok, cache} = Vitro.TextMetrics.Cache.start_link(max_entries: 4_096)
    {:ok, driver} = Vitro.Driver.Memory.start_link(text_cache: cache)

    {:ok, runtime} =
      Vitro.Runtime.start_link(
        app: VitroShowcaseApp,
        app_opts: [store_path: dets_path, auto_refresh: false, viewport: {1120.0, 720.0}],
        driver: driver,
        text_cache: cache,
        viewport: {1120.0, 720.0},
        frame_interval_ms: 0
      )

    :ok = Vitro.Runtime.flush(runtime)
    t_vm1 = System.monotonic_time(:microsecond)

    in_vm_ms = (t_vm1 - t_vm0) / 1_000.0
    {rss_out, 0} = System.cmd("ps", ["-o", "rss=", "-p", System.pid()])
    rss_kb = rss_out |> String.trim() |> String.to_integer()
    mem = :erlang.memory()
    procs = :erlang.system_info(:process_count)
    schedulers = :erlang.system_info(:schedulers)
    dirty_cpu = :erlang.system_info(:dirty_cpu_schedulers)
    dirty_io = :erlang.system_info(:dirty_io_schedulers)
    ets_tables = length(:ets.all())
    nodes = Vitro.Driver.Memory.node_count(driver)

    IO.puts(
      "VITRO_PROBE|rss_kb=#{rss_kb}|mem_total=#{mem[:total]}|mem_processes=#{mem[:processes]}|mem_binary=#{mem[:binary]}|mem_ets=#{mem[:ets]}|mem_code=#{mem[:code]}|procs=#{procs}|schedulers=#{schedulers}|dirty_cpu=#{dirty_cpu}|dirty_io=#{dirty_io}|ets=#{ets_tables}|nodes=#{nodes}|in_vm_ms=#{:erlang.float_to_binary(in_vm_ms, decimals: 2)}"
    )

    app_state = Vitro.Runtime.app_state(runtime)
    store_pid = app_state.store
    _ = Vitro.Telemetry.detach(app_state.telemetry_handler_id)

    for pid <- [runtime, store_pid, driver, cache], is_pid(pid), Process.alive?(pid) do
      try do
        GenServer.stop(pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end
    """

    File.write!(path, script)
  end
end

Vitro.Bench.ReleaseRss.run()
