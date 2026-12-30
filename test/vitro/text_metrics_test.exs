defmodule Vitro.TextMetricsTest do
  use ExUnit.Case, async: true

  alias Vitro.TextMetrics
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  defmodule CountingMeasurer do
    @behaviour Vitro.TextMetrics.Measurer

    @impl true
    def measure_batch(queries) do
      if pid = Process.get(:counting_measurer_pid) do
        send(pid, {:measure_batch_called, queries})
      end

      # Also check persistent_term / Application env if called from Cache process
      if pid = :persistent_term.get({__MODULE__, :listener}, nil) do
        send(pid, {:measure_batch_called, queries})
      end

      MonospaceMeasurer.measure_batch(queries)
    end
  end

  describe "Query normalization and cache_key" do
    test "defaults and new/1 normalize numeric fields to floats" do
      default = Query.new()

      assert %Query{
               text: "",
               font_family: "system",
               font_size: 14.0,
               font_weight: :regular,
               max_width: :infinity,
               line_height: 1.2
             } = default

      assert is_float(default.font_size)
      assert is_float(default.line_height)

      q_kw = Query.new(text: "hi", font_size: 16, line_height: 2)
      assert q_kw.font_size === 16.0
      assert q_kw.line_height === 2.0

      q_map = Query.new(%{text: "hi", font_size: 16.0, line_height: 2.0})
      assert Query.cache_key(q_kw) == Query.cache_key(q_map)
      assert Query.cache_key(q_kw) == {"hi", "system", 16.0, :regular, :infinity, 2.0}
    end
  end

  describe "MonospaceMeasurer" do
    test "empty string has 0.0 width, 1 line, and valid height/baseline" do
      q = Query.new(text: "", font_size: 10, line_height: 1.5)
      assert [%Result{} = res] = MonospaceMeasurer.measure_batch([q])

      assert res.width == 0.0
      assert res.line_count == 1
      assert_in_delta res.height, 15.0, 1.0e-6
      assert_in_delta res.baseline, 8.0, 1.0e-6
    end

    test "single line with infinity max_width uses char_width = font_size * 0.6" do
      q = Query.new(text: "hello", font_size: 10.0, line_height: 1.2, max_width: :infinity)
      assert [res] = MonospaceMeasurer.measure_batch([q])

      # 5 chars * (10 * 0.6 = 6.0) = 30.0
      assert_in_delta res.width, 30.0, 1.0e-6
      assert res.line_count == 1
      assert_in_delta res.height, 12.0, 1.0e-6
      assert_in_delta res.baseline, 8.0, 1.0e-6
    end

    test "explicit newlines split lines and compute max width" do
      q = Query.new(text: "ab\ncdefg\nh", font_size: 10.0, line_height: 1.2)
      assert [res] = MonospaceMeasurer.measure_batch([q])

      assert res.line_count == 3
      assert_in_delta res.width, 5 * 6.0, 1.0e-6
      assert_in_delta res.height, 3 * 10.0 * 1.2, 1.0e-6
    end

    test "wraps lines when numeric max_width is smaller than line width" do
      # font_size=10 -> char_width=6.0; max_width=18.0 -> 3 chars per line
      q = Query.new(text: "abcdefgh", font_size: 10.0, line_height: 1.0, max_width: 18.0)
      assert [res] = MonospaceMeasurer.measure_batch([q])

      # "abc", "def", "gh" -> 3 lines, max line chars = 3
      assert res.line_count == 3
      assert_in_delta res.width, 3 * 6.0, 1.0e-6
      assert_in_delta res.height, 30.0, 1.0e-6
    end

    test "very small positive max_width clamps to at least 1 char per line" do
      q = Query.new(text: "abc", font_size: 10.0, line_height: 1.0, max_width: 1.0)
      assert [res] = MonospaceMeasurer.measure_batch([q])

      assert res.line_count == 3
      assert_in_delta res.width, 6.0, 1.0e-6
    end

    test "uses grapheme length for unicode text and handles empty batch" do
      assert [] = MonospaceMeasurer.measure_batch([])

      # "héllo" is 5 graphemes (6 bytes in UTF-8)
      q = Query.new(text: "héllo", font_size: 10.0, line_height: 1.0)
      assert [res] = MonospaceMeasurer.measure_batch([q])
      assert_in_delta res.width, 5 * 6.0, 1.0e-6
    end
  end

  describe "Cache hits, misses, deduplication, and references" do
    test "supports both named atom and unnamed PID caches and tracks hits/misses" do
      name = :"vitro_test_cache_#{System.unique_integer([:positive])}"
      {:ok, _named_pid} = start_supervised({Cache, name: name}, id: :named_cache)
      {:ok, unnamed_pid} = start_supervised(Cache, id: :unnamed_cache)

      q1 = Query.new(text: "Alpha")
      q2 = Query.new(text: "Beta")

      for ref <- [name, unnamed_pid] do
        assert %{size: 0, hits: 0, misses: 0} = Cache.stats(ref)

        res1 = TextMetrics.measure(ref, q1)
        assert %Result{} = res1
        assert %{size: 1, hits: 0, misses: 1} = Cache.stats(ref)

        # Second identical lookup is a cache hit
        assert ^res1 = Cache.measure(ref, q1)
        assert %{size: 1, hits: 1, misses: 1} = Cache.stats(ref)

        # Batch with one hit (q1) and one miss (q2)
        assert [^res1, %Result{} = res2] = TextMetrics.measure_batch(ref, [q1, q2])
        assert res2.width > 0.0
        assert %{size: 2, hits: 2, misses: 2} = Cache.stats(ref)
      end
    end

    test "deduplicates identical misses in a single measure_batch call" do
      :persistent_term.put({CountingMeasurer, :listener}, self())

      on_exit(fn ->
        :persistent_term.erase({CountingMeasurer, :listener})
      end)

      name = :"vitro_dedup_cache_#{System.unique_integer([:positive])}"
      {:ok, _pid} = start_supervised({Cache, name: name, measurer: CountingMeasurer})

      q1 = Query.new(text: "First")
      q2 = Query.new(text: "Second")
      q3 = Query.new(text: "Third")

      batch = [q1, q2, q1, q3, q2, q1]
      results = Cache.measure_batch(name, batch)
      assert length(results) == 6

      assert_receive {:measure_batch_called, measured_queries}
      refute_receive {:measure_batch_called, _}

      # CountingMeasurer must be called ONCE with the 3 unique queries
      assert length(measured_queries) == 3
      assert MapSet.new(measured_queries) == MapSet.new([q1, q2, q3])

      # Exact order preservation
      [r1, r2, r3, r4, r5, r6] = results
      assert r1 == r3
      assert r1 == r6
      assert r2 == r5
      assert r1 != r2
      assert r2 != r4

      # Calling again with all cached queries must NOT call measurer at all
      results_again = Cache.measure_batch(name, batch)
      assert results_again == results
      refute_receive {:measure_batch_called, _}
    end

    test "clear/1 empties cache and resets stats" do
      name = :"vitro_clear_cache_#{System.unique_integer([:positive])}"
      {:ok, _pid} = start_supervised({Cache, name: name})

      q = Query.new(text: "Clear me")
      _ = Cache.measure(name, q)
      _ = Cache.measure(name, q)
      assert %{size: 1, hits: 1, misses: 1} = Cache.stats(name)

      assert :ok = Cache.clear(name)
      assert %{size: 0, hits: 0, misses: 0} = Cache.stats(name)

      _ = Cache.measure(name, q)
      assert %{size: 1, hits: 0, misses: 1} = Cache.stats(name)
    end

    test "evicts entries when exceeding max_entries" do
      name = :"vitro_bounded_cache_#{System.unique_integer([:positive])}"
      {:ok, _pid} = start_supervised({Cache, name: name, max_entries: 10})

      queries = for i <- 1..25, do: Query.new(text: "item #{i}")
      results = Cache.measure_batch(name, queries)
      assert length(results) == 25

      # Allow any asynchronous eviction cast (if used) to settle by also issuing a stats call
      stats = Cache.stats(name)
      assert stats.size <= 10
    end

    test "handles concurrent ETS reads from 60 spawned tasks safely" do
      name = :"vitro_concurrent_cache_#{System.unique_integer([:positive])}"
      {:ok, _pid} = start_supervised({Cache, name: name})

      queries = for i <- 1..20, do: Query.new(text: "concurrent #{i}")
      expected = Cache.measure_batch(name, queries)

      tasks =
        for _ <- 1..60 do
          Task.async(fn ->
            got = Cache.measure_batch(name, queries)
            assert got == expected
            :ok
          end)
        end

      assert Enum.all?(Task.await_many(tasks, 5_000), &(&1 == :ok))
      stats = Cache.stats(name)
      assert stats.misses == 20
      assert stats.hits == 60 * 20
    end

    test "TextMetrics facade delegates to Measurer modules and respects max_entries: 0" do
      q = TextMetrics.query(text: "Direct", font_size: 12)
      assert %Result{} = res = TextMetrics.measure(MonospaceMeasurer, q)
      assert [^res] = TextMetrics.measure_batch(MonospaceMeasurer, [q])

      {:ok, zero_cache} = start_supervised({Cache, max_entries: 0}, id: :zero_cache)
      assert ^res = TextMetrics.measure(zero_cache, q)
      assert ^res = TextMetrics.measure(zero_cache, q)
      assert %{size: 0, hits: 0, misses: 2} = Cache.stats(zero_cache)
    end
  end
end
