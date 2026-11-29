#include "dp_table.hpp"
#include "knapsack.hpp"
#include "knapsackdpdag_impl.hpp"
#include "phases.hpp"
#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <optional>
#include <vector>

// File-scope stats for the most recent DAG solve (single-threaded CLI use).
namespace
{
std::optional<DAGLevelView> g_last_dag_view;

/// Ready-queue scheduler switch: the levelized scheduler runs by default; set
/// KNAPSACK_DAG_PATH to a non-"0" value to use solve_dag_path.
bool use_path_scheduler()
{
	static const bool path = []() {
		const char *env = std::getenv("KNAPSACK_DAG_PATH");
		if (env == nullptr)
			return false;
		return std::strcmp(env, "0") != 0;
	}();
	return path;
}
} // namespace

/// Rebuilds the optimal item set from the shared arena once every tile has
/// written its window. Shared by the levelized and ready-queue solvers.
KnapsackSolution reconstruct_solution(DAG &dag)
{
	DpTable &dp = dag.dp_table();
	const auto weights = dag.weights_view();
	const auto values = dag.values_view();
	const int capacity = dag.capacity_value();
	const int n = static_cast<int>(weights.size());

	std::vector<int> items = dp.reconstruct_items(weights, values, capacity);
	int totalWeight = 0;
	for (const int idx : items)
		totalWeight += weights[static_cast<std::size_t>(idx)];

	return {items, dp(n, capacity), totalWeight};
}

const DAGLevelView &last_dag_view()
{
	return g_last_dag_view.value();
}

DAG &DAG::generate_vertexes()
{
	for (int b = 0; b < nb; ++b)
	{
		const int i_start = b * item_block;
		const int i_end = std::min((b + 1) * item_block, n);
		const int rows_local = i_end - i_start;
		for (int q = 0; q < nq; ++q)
		{
			const int lo = q * cap_block;
			const int width = std::min(cap_block, capacity + 1 - q * cap_block);
			// The tile owns no storage: it only records the window of the shared
			// (n + 1) x (capacity + 1) arena that it writes. row_begin is the
			// first DP row written (row i holds the optimum for the first i
			// items, so item i_start is applied on row i_start + 1).
			// The graph is pre-sized to nb * nq vertices in row-major order.
			const auto v = static_cast<Graph::vertex_descriptor>(b * nq + q);
			GraphTile nd{b, q, i_start + 1, lo, capacity + 1, rows_local, width, static_cast<int>(v)};
			get_tile(b, q) = std::move(nd);
		}
	}
	return *this;
}

// Appends the tiles of the source block that overlap the capacity range read
// by local item `item`. The range comes from the GraphTile geometry: local
// item 0 reads the skip range [col_start, col_end] and its take range shifted
// by -wi; later items read the columns left of col_start. Duplicates are
// removed once per destination tile before the edges are added.
void DAG::add_overlapping_blocks(const GraphTile &tile, std::size_t item, std::vector<int> &preds) const
{
	const int wi = weights[static_cast<std::size_t>(tile.b * item_block) + item];
	const int col_start = tile.col_start();
	const int col_end = tile.col_end();

	const auto add_dependency_range = [&](int block, int lo, int hi) {
		lo = std::max(lo, 0);
		hi = std::min(hi, capacity);
		if (lo > hi)
			return;
		const int qp_lo = lo / cap_block;
		const int qp_hi = hi / cap_block;
		for (int qp = qp_lo; qp <= qp_hi; ++qp)
			preds.push_back(get_tile(block, qp).id);
	};

	if (item == 0)
	{
		if (tile.b == 0)
			return;
		add_dependency_range(tile.b - 1, col_start, col_end);
		add_dependency_range(tile.b - 1, col_start - wi, col_end - wi);
	}
	else
		add_dependency_range(tile.b, col_start - wi, col_start - 1);
}

DAG &DAG::find_dependencies()
{
	// One buffer reused by every destination tile: predecessors are collected
	// per tile and deduplicated before adding the edges, so every edge is
	// inserted exactly once without scanning the adjacency list per item.
	std::vector<int> preds;
	preds.reserve(static_cast<std::size_t>(item_block) * 2 + 2);

	for (int b = 0; b < nb; ++b)
	{
		const int i_start = b * item_block;
		const int i_end = std::min((b + 1) * item_block, n);
		const int rows_local = i_end - i_start;
		for (int q = 0; q < nq; ++q)
		{
			const GraphTile &nd = get_tile(b, q);

			preds.clear();
			// for each local row compute the predecessor capacity range and find the block holding it
			for (int a = 0; a < rows_local; ++a)
				add_overlapping_blocks(nd, static_cast<std::size_t>(a), preds);
			// sort the predecessors so that a unique can filter the duplicates
			std::sort(preds.begin(), preds.end());
			preds.erase(std::unique(preds.begin(), preds.end()), preds.end());

			// add predecessors as edges in the directed graph
			const auto dst = static_cast<Graph::vertex_descriptor>(nd.id);
			for (const int src : preds)
				boost::add_edge(static_cast<Graph::vertex_descriptor>(src), dst, g);
		}
	}
	return *this;
}

DAG build_graph(const std::vector<int> &weights, const std::vector<int> &values, DpTable &dp, int capacity,
				int item_block, int cap_block)
{
	DAG dag(weights, values, dp, capacity, item_block, cap_block);
	dag.generate_vertexes();
	dag.find_dependencies();
	return dag;
}

DAGLevelView DAG::as_levels()
{
	DAGLevelView view(*this);

	const std::size_t V = boost::num_vertices(g);
	if (V == 0)
		return view;

	std::vector<int> level(V, 0);
	int max_level = 0;
	for (std::size_t v = 0; v < V; ++v)
	{
		for (auto e : boost::make_iterator_range(boost::in_edges(v, g)))
		{
			const auto u = boost::source(e, g);
			level[v] = std::max(level[v], level[u] + 1);
		}
		max_level = std::max(max_level, level[v]);
	}

	view.levels.resize(static_cast<std::size_t>(max_level) + 1);
	for (std::size_t v = 0; v < V; ++v)
		view.levels[static_cast<std::size_t>(level[v])].push_back(std::ref(g[v]));

	view.stats.tiles = static_cast<int>(V);
	view.stats.edges = static_cast<int>(boost::num_edges(g));
	view.stats.levels = static_cast<int>(view.levels.size());
	for (const auto &level_tiles : view.levels)
		view.stats.frontier(level_tiles.size());

	return view;
}

DAGPathView DAG::get_dependency_chain(GraphTile &tile)
{

	std::vector<std::reference_wrapper<GraphTile>> result;
	if (tile.id < 0)
		return DAGPathView(*this, tile, std::move(result));

	const std::size_t V = boost::num_vertices(g);
	std::vector<bool> visited(V, false);
	std::vector<std::size_t> stack;
	stack.push_back(static_cast<std::size_t>(tile.id));
	visited[static_cast<std::size_t>(tile.id)] = true;

	while (!stack.empty())
	{
		const auto v = stack.back();
		stack.pop_back();

		for (auto e : boost::make_iterator_range(boost::out_edges(v, g)))
		{
			const auto u = static_cast<std::size_t>(boost::target(e, g));
			if (visited[u])
				continue;

			visited[u] = true;
			result.push_back(std::ref(g[u]));
			stack.push_back(u);
		}
	}

	std::sort(result.begin(), result.end(), [](const auto &a, const auto &b) { return a.get().id < b.get().id; });
	return DAGPathView(*this, tile, std::move(result));
}

std::vector<std::reference_wrapper<GraphTile>> DAGPathView::longest_path() const
{
	if (start.id < 0)
		return {};

	Graph &g = dag.graph();
	const std::size_t V = boost::num_vertices(g);
	std::vector<int> dist(V, -1);
	std::vector<int> next(V, -1);
	const auto start_id = static_cast<std::size_t>(start.id);
	dist[start_id] = 0;

	// Vertices are in topological order, so one forward pass computes the
	// longest distance from `start` to every reachable tile.
	for (std::size_t v = 0; v < V; ++v)
	{
		if (dist[v] < 0)
			continue;

		for (auto e : boost::make_iterator_range(boost::out_edges(v, g)))
		{
			const auto u = static_cast<std::size_t>(boost::target(e, g));
			if (dist[u] < dist[v] + 1)
			{
				dist[u] = dist[v] + 1;
				next[u] = static_cast<int>(v);
			}
		}
	}

	std::size_t end = start_id;
	for (std::size_t v = 0; v < V; ++v)
		if (dist[v] > dist[end])
			end = v;

	std::vector<std::reference_wrapper<GraphTile>> path;
	for (int v = static_cast<int>(end); v >= 0; v = next[static_cast<std::size_t>(v)])
		path.push_back(std::ref(g[static_cast<std::size_t>(v)]));

	std::reverse(path.begin(), path.end());
	return path;
}

bool GraphTile::compute(const DAG &dag)
{
	bool claimed = false;
	if (!std::atomic_ref<bool>(_claimed).compare_exchange_strong(claimed, true, std::memory_order_acq_rel))
		return false;
	DpTable &dp = dag.dp_table();
	const auto weights = dag.weights_view();
	const auto values = dag.values_view();

	// Classic skip/take recurrence over the tile's own columns. Column c holds
	// capacity col_begin + c; a row splits in two ranges:
	//   [0, c_fit)         item does not fit (col_begin + c < wi): copy the
	//                      row above;
	//   [c_fit, width)     take: max(skip, dp[i-1][w - wi] + pi). The source
	//                      cell lies in the global prev row, which the DAG
	//                      predecessors (row above and same-row left tiles)
	//                      have already completed.
	//
	// p/q are already shifted to this tile's first column: indexing them by the
	// local offset c (instead of recomputing col_begin + c) lets -O3 vectorize
	// both loops. The take loop counts from 0 over n_take instead of running
	// c from c_fit: with a c_fit-derived lower bound GCC's iteration-count
	// analysis fails ("number of iterations cannot be computed") and skips the
	// vectorization; the two forms are equivalent because c = c_fit + k.
	for (int a = 0; a < rows; ++a)
	{
		const int i = row_begin + a; // DP row written; item i - 1
		const int wi = weights[i - 1];
		const int pi = values[i - 1];
		const int *p = dp.row(i - 1).data() + col_begin;
		int *q = dp.row(i).data() + col_begin;
		const int c_fit = std::clamp(wi - col_begin, 0, width);
		for (int c = 0; c < c_fit; ++c)
			q[c] = p[c];
		// c_fit = clamp(wi - col_begin, 0, width), so for c >= c_fit the cell
		// p[c - wi] = prev[col_begin + c - wi] is a valid previous-row cell
		// (index >= 0). n_take <= 0 simply empties the loop.
		const int n_take = width - c_fit;
		for (int k = 0; k < n_take; ++k)
		{
			const int c = c_fit + k;
			// this istruction is already vectorized in -O3
			q[c] = std::max(p[c], p[c - wi] + pi);
		}
	}

	return true;
}

KnapsackSolution DAGLevelView::compute() const
{
	// Tiles with the same longest-path level have no dependency path between
	// them and can therefore be evaluated in parallel.
	for (const auto &level : levels)
	{
		OpenMPScopedPhaseTimer levelPhase("KnapsackDPDAG::LevelCompute");
#pragma omp parallel for
		for (std::size_t t = 0; t < level.size(); ++t)
			level[t].get().compute(dag);
	}

	return reconstruct_solution(dag);
}

KnapsackSolution solve_dag(DAG &dag)
{
	return dag.as_levels().compute();
}

KnapsackSolution knapsackdpdag(const std::vector<int> &weights, const std::vector<int> &values, int capacity,
							   int item_block, int cap_block, FirstTouchMode first_touch)
{
	const int n = static_cast<int>(weights.size());
	if (cap_block == 0)
		cap_block = std::max(1, (capacity + 1) / 10);

	PhaseTimes::instance().clear();
	// Both heap-owned so that their destruction can be timed as one phase
	// (see the teardown scope at the end of this function).
	auto dp = std::make_unique<DpTable>();
	std::unique_ptr<DAG> dag;
	{
		ScopedPhaseTimer phase("graph_build");
		OpenMPScopedPhaseTimer graphBuildPhase("GraphBuild");
		dag = std::make_unique<DAG>(build_graph(weights, values, *dp, capacity, item_block, cap_block));
	}
	{
		// Single DP arena shared by every tile: allocation and first touch stay
		// one phase, as before. initialize zeroes row 0 (the b == 0 boundary
		// row) and applies the same FirstTouchMode policy as knapsackdp.
		ScopedPhaseTimer phase("first_touch");
		dp->resize(n + 1, capacity + 1);
		dp->initialize(first_touch);
	}
	KnapsackSolution solution;
	{
		ScopedPhaseTimer phase("compute");
		OpenMPScopedPhaseTimer solvePhase("Dag Solve");
		solution = use_path_scheduler() ? solve_dag_path(*dag) : solve_dag(*dag);
	}

	// DAG statistics: compute levels serially (outside any parallel region)
	// and record tiles/edges/levels plus the wavefront-width summary. This is
	// bookkeeping for the report, timed as its own phase so that it can be
	// excluded from the solver time.
	std::optional<ScopedPhaseTimer> statsPhase(std::in_place, "stats");
	g_last_dag_view.emplace(dag->as_levels());
	statsPhase.reset();

	// Freeing the arena (the dominant allocation) and the tile graph is a
	// measurable cost at large sizes: record it as a phase of its own so that
	// the solver wall time is fully accounted for.
	{
		ScopedPhaseTimer teardownPhase("teardown");
		dag.reset();
		dp.reset();
	}
	return solution;
}
