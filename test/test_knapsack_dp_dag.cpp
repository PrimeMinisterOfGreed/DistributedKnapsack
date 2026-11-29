#include "Knapsack/knapsack.hpp"
#include "Knapsack/knapsackdpdag_impl.hpp"
#include <algorithm>
#include <atomic>
#include <barrier>
#include <cstdint>
#include <gtest/gtest.h>
#include <omp.h>
#include <random>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace
{
/// Classic (n + 1) x (capacity + 1) DP table used as the cell-by-cell
/// reference: same recurrence both solvers implement.
std::vector<std::vector<int>> reference_dp(const std::vector<int> &weights, const std::vector<int> &values,
										   int capacity)
{
	const int n = static_cast<int>(weights.size());
	std::vector<std::vector<int>> dp(static_cast<std::size_t>(n) + 1,
									 std::vector<int>(static_cast<std::size_t>(capacity) + 1, 0));
	for (int i = 1; i <= n; ++i)
	{
		const int wi = weights[static_cast<std::size_t>(i - 1)];
		const int vi = values[static_cast<std::size_t>(i - 1)];
		for (int w = 0; w <= capacity; ++w)
		{
			dp[static_cast<std::size_t>(i)][static_cast<std::size_t>(w)] =
				wi <= w ? std::max(dp[static_cast<std::size_t>(i - 1)][static_cast<std::size_t>(w)],
								   dp[static_cast<std::size_t>(i - 1)][static_cast<std::size_t>(w - wi)] + vi)
						: dp[static_cast<std::size_t>(i - 1)][static_cast<std::size_t>(w)];
		}
	}
	return dp;
}

/// Allocates the shared arena and applies the requested initialization mode:
/// exactly the sequence used by knapsackdpdag (allocation + initialize).
void prepare_arena(DpTable &dp, int n, int capacity, FirstTouchMode mode)
{
	dp.resize(n + 1, capacity + 1);
	dp.initialize(mode);
}

/// Compares every cell of `dp` with the reference table.
void expect_arena_matches(const DpTable &dp, const std::vector<std::vector<int>> &reference, const std::string &context)
{
	ASSERT_EQ(dp.rows(), static_cast<Eigen::Index>(reference.size())) << context;
	ASSERT_EQ(dp.cols(), static_cast<Eigen::Index>(reference.front().size())) << context;
	for (int i = 0; i < static_cast<int>(reference.size()); ++i)
	{
		for (int w = 0; w < static_cast<int>(reference.front().size()); ++w)
		{
			SCOPED_TRACE(context + " i=" + std::to_string(i) + " w=" + std::to_string(w));
			EXPECT_EQ(dp(i, w), reference[static_cast<std::size_t>(i)][static_cast<std::size_t>(w)]);
		}
	}
}

struct NamedMode
{
	FirstTouchMode mode;
	const char *name;
};

constexpr NamedMode kModes[] = {
	{FirstTouchMode::Full, "full"}, {FirstTouchMode::Prefault, "prefault"}, {FirstTouchMode::Row0, "row0"}};

/// Expected immediate predecessors of one local item. Above-block tiles for
/// local item 0, same-row left tiles for the later local items.
std::vector<int> expected_predecessors(const GraphTile &tile, int b, int q, int nq, int cap_block, int capacity,
									   const std::vector<int> &weights, int item_block, int a)
{
	std::vector<int> deps;
	const auto add_overlapping_blocks = [&](int block, int lo, int hi) {
		lo = std::max(lo, 0);
		hi = std::min(hi, capacity);
		if (lo > hi)
			return;
		const int qp_lo = lo / cap_block;
		const int qp_hi = hi / cap_block;
		for (int qp = qp_lo; qp <= qp_hi; ++qp)
			deps.push_back(block * nq + qp);
	};

	const int wi = weights[static_cast<std::size_t>(b * item_block + a)];
	const int lo = tile.col_begin;
	const int hi = tile.col_begin + tile.width - 1;
	if (a == 0)
	{
		if (b > 0)
		{
			add_overlapping_blocks(b - 1, lo, hi);
			add_overlapping_blocks(b - 1, lo - wi, hi - wi);
		}
	}
	else
	{
		add_overlapping_blocks(b, lo - wi, lo - 1);
	}

	std::sort(deps.begin(), deps.end());
	deps.erase(std::unique(deps.begin(), deps.end()), deps.end());
	return deps;
}

/// Restores the previous OpenMP thread count on scope exit.
class ScopedOmpThreads
{
  public:
	explicit ScopedOmpThreads(int threads) : previous_(omp_get_max_threads())
	{
		omp_set_num_threads(threads);
	}
	~ScopedOmpThreads()
	{
		omp_set_num_threads(previous_);
	}
	ScopedOmpThreads(const ScopedOmpThreads &) = delete;
	ScopedOmpThreads &operator=(const ScopedOmpThreads &) = delete;

  private:
	int previous_;
};

/// Test-only arena: extends DpTable with a sentinel pre-fill so the solver
/// tests can prove that every cell they read is overwritten by the compute
/// phase. The production DpTable has no such hook.
class TestDpTable : public DpTable
{
  public:
	static constexpr int kSentinel = 1234567;

	void fill_rows_sentinel()
	{
		const std::int64_t stride = static_cast<std::int64_t>(cols());
		const std::int64_t total = static_cast<std::int64_t>(rows()) * stride;
		int *cells = data();
#pragma omp parallel for schedule(static)
		for (std::int64_t idx = stride; idx < total; ++idx)
			cells[idx] = kSentinel;
	}
};
} // namespace

// Solver-level agreement: the levelized DAG solver fills the shared arena with
// the same values as the classic DP, not just the same optimum.
TEST(KnapsackDPDAG, TiledSolverMatchesClassicDP)
{
	const std::vector<int> weights{1, 2, 3, 4};
	const std::vector<int> values{1, 6, 10, 16};
	constexpr int capacity = 7;

	const auto classic = knapsackdp(weights, values, capacity);
	const auto reference = reference_dp(weights, values, capacity);

	for (int item_block : {1, 2, 4, 10})
	{
		for (int cap_block : {1, 3, 7})
		{
			DpTable dp;
			prepare_arena(dp, static_cast<int>(weights.size()), capacity, FirstTouchMode::Prefault);
			auto dag = build_graph(weights, values, dp, capacity, item_block, cap_block);
			const int best = solve_dag(dag).totalValue;

			EXPECT_EQ(best, classic.totalValue) << "item_block=" << item_block << " cap_block=" << cap_block;
			expect_arena_matches(
				dp, reference, "item_block=" + std::to_string(item_block) + " cap_block=" + std::to_string(cap_block));
		}
	}
}

// The ready-queue scheduler must fill the shared arena exactly like the
// levelized solver and the classic DP, at several thread counts.
TEST(KnapsackDPDAG, PathSolverMatchesClassicDP)
{
	const std::vector<int> weights{1, 2, 3, 4, 5, 6, 7};
	const std::vector<int> values{1, 6, 10, 16, 3, 8, 12};
	constexpr int capacity = 23;

	const auto classic = knapsackdp(weights, values, capacity);
	const auto reference = reference_dp(weights, values, capacity);
	const int n = static_cast<int>(weights.size());

	for (const auto &[mode, mode_name] : kModes)
	{
		for (int threads : {1, 2, 4, 8})
		{
			ScopedOmpThreads guard(threads);
			for (int item_block : {1, 2, 3, 4, 10})
			{
				for (int cap_block : {1, 2, 3, 5, 7})
				{
					const std::string context =
						std::string("mode=") + mode_name + " threads=" + std::to_string(threads) +
						" item_block=" + std::to_string(item_block) + " cap_block=" + std::to_string(cap_block);

					DpTable dp;
					prepare_arena(dp, n, capacity, mode);
					auto dag = build_graph(weights, values, dp, capacity, item_block, cap_block);
					const auto solution = solve_dag_path(dag);

					EXPECT_EQ(solution.totalValue, classic.totalValue) << context;
					EXPECT_EQ(solution.totalWeight, classic.totalWeight) << context;
					EXPECT_EQ(solution.items, classic.items) << context;
					expect_arena_matches(dp, reference, context);
				}
			}
		}
	}
}

TEST(KnapsackDPDAG, PublicInterfaceMatchesClassicOnRandomInstances)
{
	std::mt19937 rng(7);
	for (int trial = 0; trial < 5; ++trial)
	{
		const int n = 1 + static_cast<int>(rng() % 40);
		std::vector<int> weights(n), values(n);
		const int capacity = 20 + static_cast<int>(rng() % 200);
		for (int i = 0; i < n; ++i)
		{
			weights[i] = 1 + static_cast<int>(rng() % 100);
			values[i] = 1 + static_cast<int>(rng() % 10);
		}

		const auto classic = knapsackdp(weights, values, capacity);
		const auto dag = knapsackdpdag(weights, values, capacity);

		EXPECT_EQ(dag.totalValue, classic.totalValue) << "trial=" << trial;
		EXPECT_EQ(dag.totalWeight, classic.totalWeight) << "trial=" << trial;
		EXPECT_EQ(dag.items, classic.items) << "trial=" << trial;
	}
}

// Verifies the embedded tile geometry and that the DAG edges are exactly the
// union of the expected immediate predecessors of every local item.
TEST(KnapsackDPDAG, GraphTileGeometryAndEdges)
{
	const std::vector<int> weights{1, 2, 3, 4};
	const std::vector<int> values{1, 6, 10, 16};
	constexpr int capacity = 7;

	for (int item_block : {1, 2, 4, 10})
	{
		for (int cap_block : {1, 3, 7})
		{
			DpTable dp;
			auto dag = build_graph(weights, values, dp, capacity, item_block, cap_block);
			auto &g = dag.graph();

			const int n = static_cast<int>(weights.size());
			const int nb = (n + item_block - 1) / item_block;
			const int nq = (capacity + cap_block) / cap_block;

			// Coverage: rows 1..n and columns 0..capacity are each written
			// exactly once by the union of the tile windows; row 0 (the base
			// case) is not owned by any tile.
			std::vector<int> row_coverage(static_cast<std::size_t>(n) + 1, 0);
			std::vector<int> col_coverage(static_cast<std::size_t>(capacity) + 1, 0);

			for (int b = 0; b < nb; ++b)
			{
				const int i_start = b * item_block;
				const int i_end = std::min((b + 1) * item_block, n);
				const int rows_local = i_end - i_start;
				for (int q = 0; q < nq; ++q)
				{
					const auto v = static_cast<Graph::vertex_descriptor>(b * nq + q);
					const GraphTile &nd = g[v];

					// 1. Geometry of the embedded tile coverage.
					EXPECT_EQ(nd.b, b);
					EXPECT_EQ(nd.q, q);
					EXPECT_EQ(nd.row_begin, i_start + 1) << "b=" << b << " q=" << q;
					EXPECT_EQ(nd.col_begin, q * cap_block) << "b=" << b << " q=" << q;
					EXPECT_EQ(nd.stride, capacity + 1) << "b=" << b << " q=" << q;
					EXPECT_EQ(nd.rows, rows_local) << "b=" << b << " q=" << q;
					EXPECT_EQ(nd.width, std::min(cap_block, capacity + 1 - nd.col_begin))
						<< "b=" << b << " q=" << q << " cap_block=" << cap_block;
					for (int r = nd.row_begin; r < nd.row_begin + nd.rows; ++r)
						++row_coverage[static_cast<std::size_t>(r)];
					for (int c = nd.col_begin; c < nd.col_begin + nd.width; ++c)
						++col_coverage[static_cast<std::size_t>(c)];

					// 2. The graph edges are exactly the union of the expected
					// immediate predecessors of every local item.
					std::vector<int> union_deps;
					for (int a = 0; a < rows_local; ++a)
					{
						const auto expected =
							expected_predecessors(nd, b, q, nq, cap_block, capacity, weights, item_block, a);
						union_deps.insert(union_deps.end(), expected.begin(), expected.end());
					}

					// 3. Deduplicate the union and compare it with the incoming edges.
					std::sort(union_deps.begin(), union_deps.end());
					union_deps.erase(std::unique(union_deps.begin(), union_deps.end()), union_deps.end());
					EXPECT_EQ(static_cast<std::size_t>(boost::in_degree(v, g)), union_deps.size())
						<< "b=" << b << " q=" << q << " cap_block=" << cap_block;
					for (const int src : union_deps)
					{
						const auto [e, exists] = boost::edge(static_cast<Graph::vertex_descriptor>(src), v, g);
						(void)e;
						EXPECT_TRUE(exists) << "missing edge " << src << " -> " << v << " b=" << b << " q=" << q
											<< " cap_block=" << cap_block << " item_block=" << item_block;
					}
				}
			}

			// Every tile of an item-block covers the same rows, so each row
			// 1..n is claimed by all nq capacity tiles; every tile of a
			// capacity-block covers the same columns, so each column is claimed
			// by all nb item-blocks. Row 0 is never claimed.
			EXPECT_EQ(row_coverage.front(), 0) << "item_block=" << item_block << " cap_block=" << cap_block;
			for (int i = 1; i <= n; ++i)
				EXPECT_EQ(row_coverage[static_cast<std::size_t>(i)], nq)
					<< "i=" << i << " item_block=" << item_block << " cap_block=" << cap_block;
			for (int w = 0; w <= capacity; ++w)
				EXPECT_EQ(col_coverage[static_cast<std::size_t>(w)], nb)
					<< "w=" << w << " item_block=" << item_block << " cap_block=" << cap_block;
		}
	}
}

// Vertices are created in row-major tile order and every dependency edge goes
// from a lower to a higher descriptor, so the descriptor order is a valid
// topological order. This is what lets solve_dag_path seed sources without an
// explicit topological sort.
TEST(KnapsackDPDAG, GraphVerticesAreTopologicallyOrdered)
{
	struct Instance
	{
		std::vector<int> weights;
		std::vector<int> values;
		int capacity;
	};

	const std::vector<Instance> instances = {
		{{1, 2, 3, 4}, {1, 6, 10, 16}, 17},
		{{3, 4, 5, 8, 9, 2, 0}, {4, 5, 8, 9, 10, 3, 7}, 23},
		{{1, 1, 1, 1, 1, 1}, {2, 3, 4, 5, 6, 7}, 10},
	};

	for (const auto &instance : instances)
	{
		for (int item_block : {1, 2, 3, 10})
		{
			for (int cap_block : {1, 2, 3, 7})
			{
				DpTable dp;
				auto dag = build_graph(instance.weights, instance.values, dp, instance.capacity, item_block, cap_block);
				auto &g = dag.graph();

				const auto edges = boost::edges(g);
				for (auto ei = edges.first; ei != edges.second; ++ei)
				{
					const auto src = boost::source(*ei, g);
					const auto dst = boost::target(*ei, g);
					EXPECT_LT(src, dst) << "edge " << src << " -> " << dst << " item_block=" << item_block
										<< " cap_block=" << cap_block;
				}

				const DAGLevelView view = dag.as_levels();
				std::vector<int> level(boost::num_vertices(g), 0);
				for (std::size_t l = 0; l < view.levels.size(); ++l)
					for (const auto &tile : view.levels[l])
						level[static_cast<std::size_t>(tile.get().id)] = static_cast<int>(l);

				for (auto ei = edges.first; ei != edges.second; ++ei)
				{
					const auto src = boost::source(*ei, g);
					const auto dst = boost::target(*ei, g);
					EXPECT_LT(level[static_cast<std::size_t>(src)], level[static_cast<std::size_t>(dst)])
						<< "edge " << src << " -> " << dst;
				}
			}
		}
	}
}

// Two threads racing to compute the same tile: the atomic claim must let
// exactly one of them run the recurrence, and the window it writes must still
// match the reference DP.
TEST(KnapsackDPDAG, ConcurrentComputeClaimsTileOnce)
{
	const std::vector<int> weights{1, 2, 3};
	const std::vector<int> values{4, 5, 6};
	constexpr int capacity = 5;
	constexpr int item_block = 2;
	constexpr int cap_block = 3;

	DpTable dp;
	prepare_arena(dp, static_cast<int>(weights.size()), capacity, FirstTouchMode::Prefault);
	auto dag = build_graph(weights, values, dp, capacity, item_block, cap_block);
	const auto reference = reference_dp(weights, values, capacity);

	GraphTile &tile = dag.get_tile(0, 0);
	std::barrier start(3);
	std::atomic<int> computed{0};
	const auto worker = [&] {
		start.arrive_and_wait();
		if (tile.compute(dag))
			computed.fetch_add(1, std::memory_order_relaxed);
	};

	std::thread first(worker);
	std::thread second(worker);
	start.arrive_and_wait();
	first.join();
	second.join();

	EXPECT_EQ(computed.load(std::memory_order_relaxed), 1);
	EXPECT_FALSE(tile.compute(dag)); // the claim survives the race

	for (int a = 0; a < tile.rows; ++a)
	{
		for (int c = 0; c < tile.width; ++c)
		{
			const int i = tile.row_begin + a;
			const int w = tile.col_begin + c;
			EXPECT_EQ(dp(i, w), reference[static_cast<std::size_t>(i)][static_cast<std::size_t>(w)])
				<< "i=" << i << " w=" << w;
		}
	}
}

// The dependency chain contains every transitive successor exactly once.
TEST(KnapsackDPDAG, DependencyChainReturnsAllSuccessors)
{
	const std::vector<int> weights{1, 1};
	const std::vector<int> values{1, 1};
	constexpr int capacity = 1;

	DpTable dp;
	auto dag = build_graph(weights, values, dp, capacity, 1, 1);

	const auto ids_of = [](const auto &tiles) {
		std::vector<int> ids;
		for (const auto &tile : tiles)
			ids.push_back(tile.get().id);
		return ids;
	};

	const DAGPathView start_view = dag.get_dependency_chain(dag.get_tile(0, 0));
	EXPECT_EQ(ids_of(start_view.tiles), (std::vector<int>{2, 3}));
	EXPECT_EQ(ids_of(start_view.longest_path()), (std::vector<int>{0, 2}));

	const DAGPathView upper_view = dag.get_dependency_chain(dag.get_tile(0, 1));
	EXPECT_EQ(ids_of(upper_view.tiles), (std::vector<int>{3}));
	EXPECT_EQ(ids_of(upper_view.longest_path()), (std::vector<int>{1, 3}));

	const DAGPathView leaf_view = dag.get_dependency_chain(dag.get_tile(1, 0));
	EXPECT_TRUE(leaf_view.tiles.empty());
	EXPECT_EQ(ids_of(leaf_view.longest_path()), (std::vector<int>{2}));

	GraphTile invalid;
	const DAGPathView invalid_view = dag.get_dependency_chain(invalid);
	EXPECT_TRUE(invalid_view.tiles.empty());
	EXPECT_TRUE(invalid_view.longest_path().empty());
}

// A root is a tile with no predecessor (in-degree 0). Because roots have no
// incoming edges, no dependency chain rooted at another tile can contain them,
// so get_dependency_chain + longest_path yields root-distinct paths whenever
// more than one root exists.
TEST(KnapsackDPDAG, RootPathsAreRootDistinct)
{
	const auto ids_of = [](const auto &tiles) {
		std::vector<int> ids;
		for (const auto &tile : tiles)
			ids.push_back(tile.get().id);
		return ids;
	};

	// Zero weights remove every same-row left dependency, so the whole b=0 row
	// consists of roots while b>0 tiles still depend on the row above.
	{
		const std::vector<int> weights{0, 0, 0, 0};
		const std::vector<int> values{1, 2, 3, 4};
		constexpr int capacity = 5;
		constexpr int item_block = 2;
		constexpr int cap_block = 2;

		DpTable dp;
		auto dag = build_graph(weights, values, dp, capacity, item_block, cap_block);
		auto &g = dag.graph();

		std::vector<std::size_t> roots;
		for (std::size_t v = 0; v < boost::num_vertices(g); ++v)
			if (boost::in_degree(v, g) == 0)
				roots.push_back(v);

		ASSERT_GT(roots.size(), 1u) << "the zero-weight instance must expose several roots";

		std::vector<std::vector<int>> paths;
		for (const std::size_t root : roots)
		{
			EXPECT_EQ(boost::in_degree(root, g), 0u);

			const DAGPathView view = dag.get_dependency_chain(g[root]);
			const auto path = view.longest_path();
			ASSERT_FALSE(path.empty());
			EXPECT_EQ(path.front().get().id, static_cast<int>(root));

			// Neither the chain nor the path contains another root.
			const auto chain_ids = ids_of(view.tiles);
			const auto path_ids = ids_of(path);
			for (const std::size_t other : roots)
			{
				if (other == root)
					continue;
				EXPECT_EQ(std::count(chain_ids.begin(), chain_ids.end(), static_cast<int>(other)), 0);
				EXPECT_EQ(std::count(path_ids.begin(), path_ids.end(), static_cast<int>(other)), 0);
			}

			// Consecutive path tiles are connected by a real dependency edge.
			for (std::size_t k = 1; k < path.size(); ++k)
				EXPECT_TRUE(boost::edge(static_cast<std::size_t>(path[k - 1].get().id),
										static_cast<std::size_t>(path[k].get().id), g)
								.second);

			paths.push_back(path_ids);
		}

		// Every root appears in exactly one path: its own.
		for (std::size_t i = 0; i < roots.size(); ++i)
			for (std::size_t j = 0; j < paths.size(); ++j)
				EXPECT_EQ(std::count(paths[j].begin(), paths[j].end(), static_cast<int>(roots[i])) > 0, i == j);
	}

	// Positive weights and more than one local item: the top-left tile is the
	// only root, so distinct-root paths cannot be generated here.
	{
		const std::vector<int> weights{1, 2, 3, 4};
		const std::vector<int> values{1, 6, 10, 16};
		constexpr int capacity = 7;

		DpTable dp;
		auto dag = build_graph(weights, values, dp, capacity, 4, 3);
		auto &g = dag.graph();

		std::vector<std::size_t> roots;
		for (std::size_t v = 0; v < boost::num_vertices(g); ++v)
			if (boost::in_degree(v, g) == 0)
				roots.push_back(v);

		ASSERT_EQ(roots.size(), 1u);
		EXPECT_EQ(roots.front(), 0u);
		EXPECT_FALSE(dag.get_dependency_chain(g[roots.front()]).tiles.empty());
	}

	// Configuration C geometry: positive weights and many local items make the
	// top-left tile the only root, so root-distinct paths do not exist there.
	{
		const std::vector<int> weights(20000, 1);
		const std::vector<int> values(20000, 1);

		DpTable dp;
		auto dag = build_graph(weights, values, dp, 20000, 200, 2000);
		auto &g = dag.graph();

		std::size_t roots = 0;
		for (std::size_t v = 0; v < boost::num_vertices(g); ++v)
			roots += boost::in_degree(v, g) == 0 ? 1 : 0;
		EXPECT_EQ(roots, 1u);
	}
}

// Cell-by-cell agreement with the classic DP over edge cases and block sizes
// that do not divide n / capacity. The three first-touch modes only change how
// the arena is brought into memory, never its final content.
TEST(KnapsackDPDAG, ArenaMatchesReferenceCellByCell)
{
	struct Case
	{
		const char *name;
		std::vector<int> weights;
		std::vector<int> values;
		int capacity;
	};

	const std::vector<Case> cases = {
		{"n=0", {}, {}, 10},
		{"capacity=0", {1, 2, 3}, {5, 6, 7}, 0},
		{"capacity<min_weight", {7, 9, 12}, {10, 20, 30}, 5},
		{"capacity=sum_weights", {1, 2, 3, 4}, {1, 6, 10, 16}, 10},
		{"capacity>sum_weights", {1, 2, 3, 4}, {1, 6, 10, 16}, 40},
		{"single_item_fits", {5}, {9}, 5},
		{"single_item_too_heavy", {5}, {9}, 4},
		{"zero_weights", {0, 0, 3, 4}, {5, 7, 10, 16}, 7},
		{"zero_values", {2, 3, 4}, {0, 0, 0}, 6},
		{"zero_weight_zero_value", {0, 2}, {0, 5}, 2},
		{"item_block_does_not_divide_n", {3, 1, 4, 1, 5, 9, 2}, {2, 7, 1, 8, 2, 8, 1}, 17},
		{"cap_block_does_not_divide_capacity", {2, 5, 3, 7, 1}, {3, 9, 4, 11, 2}, 10},
	};

	for (const auto &c : cases)
	{
		const int n = static_cast<int>(c.weights.size());
		const auto reference = reference_dp(c.weights, c.values, c.capacity);
		for (const auto &[mode, mode_name] : kModes)
		{
			for (int item_block : {1, 2, 3, 4, 10})
			{
				for (int cap_block : {1, 2, 3, 7})
				{
					const std::string context = std::string(c.name) + " mode=" + mode_name +
												" item_block=" + std::to_string(item_block) +
												" cap_block=" + std::to_string(cap_block);

					DpTable dp;
					prepare_arena(dp, n, c.capacity, mode);
					auto dag = build_graph(c.weights, c.values, dp, c.capacity, item_block, cap_block);
					const int best = solve_dag(dag).totalValue;

					EXPECT_EQ(best, reference[static_cast<std::size_t>(n)][static_cast<std::size_t>(c.capacity)])
						<< context;
					expect_arena_matches(dp, reference, context);
				}
			}
		}
	}
}

// DAGStats must describe the graph that the solver actually traverses.
TEST(KnapsackDPDAG, StatsDescribeTheBuiltGraph)
{
	const std::vector<int> weights{1, 2, 3, 4, 5, 6, 7};
	const std::vector<int> values{1, 6, 10, 16, 3, 8, 12};
	constexpr int capacity = 17;
	constexpr int item_block = 3;
	constexpr int cap_block = 4;

	const auto sol = knapsackdpdag(weights, values, capacity, item_block, cap_block);
	const auto stats = last_dag_view().get_dag_stats();

	const int n = static_cast<int>(weights.size());
	const int nb = (n + item_block - 1) / item_block;
	const int nq = (capacity + cap_block) / cap_block;

	EXPECT_EQ(stats.tiles, nb * nq);
	EXPECT_GT(stats.levels, 0);
	EXPECT_LE(ba::max(stats.frontier), static_cast<double>(stats.tiles));
	EXPECT_GE(ba::min(stats.frontier), 0.0);

	DpTable dp;
	auto dag = build_graph(weights, values, dp, capacity, item_block, cap_block);
	auto &g = dag.graph();
	EXPECT_EQ(stats.edges, static_cast<int>(boost::num_edges(g)));

	const DAGLevelView view = dag.as_levels();
	const DAGLevelViewStats &view_stats = view.get_dag_stats();
	EXPECT_EQ(stats.levels, view_stats.levels);
	EXPECT_EQ(stats.tiles, view_stats.tiles);
	EXPECT_EQ(stats.edges, view_stats.edges);

	const auto classic = knapsackdp(weights, values, capacity);
	EXPECT_EQ(sol.totalValue, classic.totalValue);
}

// Sentinel on the shared arena: rows 1..n are pre-filled with a sentinel before
// initialize. Row0 and Prefault leave them uninitialized (Prefault only
// stores the first byte of every page), so the result is correct only if every
// tile overwrites each cell it later reads. The full table is compared with the
// classic reference, at several thread counts to give a missing dependency a
// chance to show up.
TEST(KnapsackDPDAG, SentinelArenaIsFullyOverwritten)
{
	const std::vector<int> weights{3, 4, 5, 8, 9, 2, 0};
	const std::vector<int> values{4, 5, 8, 9, 10, 3, 7};
	constexpr int capacity = 20;
	const int n = static_cast<int>(weights.size());
	const auto reference = reference_dp(weights, values, capacity);

	for (const auto &[mode, mode_name] : kModes)
	{
		if (mode == FirstTouchMode::Full)
			continue; // Full zeroes every row: it would not exercise the invariant.
		for (int threads : {1, 2, 4})
		{
			ScopedOmpThreads guard(threads);
			for (int item_block : {1, 2, 3, 4, 10})
			{
				for (int cap_block : {1, 3, 7})
				{
					const std::string context =
						std::string("mode=") + mode_name + " threads=" + std::to_string(threads) +
						" item_block=" + std::to_string(item_block) + " cap_block=" + std::to_string(cap_block);

					TestDpTable dp;
					dp.resize(n + 1, capacity + 1);
					dp.fill_rows_sentinel();
					dp.initialize(mode);

					auto dag = build_graph(weights, values, dp, capacity, item_block, cap_block);
					const int best = solve_dag(dag).totalValue;

					EXPECT_EQ(best, reference[static_cast<std::size_t>(n)][static_cast<std::size_t>(capacity)])
						<< context;
					expect_arena_matches(dp, reference, context);
				}
			}
		}
	}
}
