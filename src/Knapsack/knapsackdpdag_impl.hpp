#pragma once
#include "dp_table.hpp"
#include <Eigen/src/Core/Matrix.h>
#include <algorithm>
#include <boost/accumulators/accumulators.hpp>
#include <boost/accumulators/statistics/max.hpp>
#include <boost/accumulators/statistics/mean.hpp>
#include <boost/accumulators/statistics/median.hpp>
#include <boost/accumulators/statistics/min.hpp>
#include <boost/accumulators/statistics/stats.hpp>
#include <boost/graph/adjacency_list.hpp>
#include <boost/graph/graph_selectors.hpp>
#include <cstddef>
#include <functional>
#include <span>
#include <utility>
#include <vector>

struct DAG;

/**
 * @brief One tile of the DP arena.
 *
 * The tile owns no storage: `row_begin`/`col_begin`/`rows`/`width` describe
 * the window of the shared (n + 1) x (capacity + 1) row-major arena that the
 * tile writes. Predecessors are encoded only as graph edges; the tile keeps
 * the geometry needed to compute its window and its graph vertex id.
 */
struct GraphTile
{
  private:
	bool _claimed{false};

  public:
	int b = 0;		   // tile grid coordinates
	int q = 0;		   // tile grid coordinates
	int row_begin = 0; // first DP row written by the tile (= i_start + 1)
	int col_begin = 0; // first DP column owned by the tile (= q * cap_block)
	int stride = 0;	   // DP table row stride (= capacity + 1)
	int rows = 0;	   // rows written by the tile (= rows_local)
	int width = 0;	   // columns owned by the tile
	int id = -1;	   // graph vertex descriptor (= b * nq + q)

	GraphTile() = default;

	GraphTile(int b, int q, int row_begin, int col_begin, int stride, int rows_local, int width, int id)
		: b(b), q(q), row_begin(row_begin), col_begin(col_begin), stride(stride), rows(rows_local), width(width), id(id)
	{
	}

	int col_start() const
	{
		return col_begin;
	}

	int col_end() const
	{
		return col_begin + width - 1;
	}

	/// Writes this tile's window of the shared DP arena.
	///
	/// Returns true when this call claimed the tile and performed the writes,
	/// false when another caller had already claimed it.
	bool compute(const DAG &dag);
};

namespace dag_detail
{
using Graph = boost::adjacency_list<boost::vecS, boost::vecS, boost::bidirectionalS,
									boost::property<boost::vertex_index_t, int, GraphTile>>;
} // namespace dag_detail
using Graph = dag_detail::Graph;

namespace ba = boost::accumulators;

/** @brief Wavefront-width summary (mean/median/min/max over level bucket sizes). */
using FrontierAcc = ba::accumulator_set<double, ba::stats<ba::tag::mean, ba::tag::median, ba::tag::min, ba::tag::max>>;

/** @brief Aggregate statistics about the last solved tile-dependency DAG. */
struct DAGLevelViewStats
{
	int tiles;			  // number of tiles (vertices)
	int edges;			  // number of dependency edges
	int levels;			  // number of longest-path levels (max_level + 1)
	FrontierAcc frontier; // wavefront-width summary over the level buckets
	DAGLevelViewStats() : tiles(0), edges(0), levels(0)
	{
	}
};

/** @brief Longest-path level buckets plus the graph statistics they imply. */
struct DAGLevelView
{
	DAG &dag;
	std::vector<std::vector<std::reference_wrapper<GraphTile>>> levels;
	DAGLevelViewStats stats;

	explicit DAGLevelView(DAG &dag) : dag(dag)
	{
	}

	const DAGLevelViewStats &get_dag_stats() const
	{
		return stats;
	}

	KnapsackSolution compute() const;
};

/** @brief The transitive dependency successors of one tile. */
struct DAGPathView
{
	using Vertices = std::vector<std::reference_wrapper<GraphTile>>;
	DAG &dag;
	GraphTile &start;
	Vertices tiles;

	DAGPathView(DAG &dag, GraphTile &start, std::vector<std::reference_wrapper<GraphTile>> tiles)
		: dag(dag), start(start), tiles(std::move(tiles))
	{
	}

	/// Longest path starting at `start`, measured in tiles.
	Vertices longest_path() const;
};

/** @brief Builds the tile graph in row-major vertex order. */
struct DAG
{
  private:
	int item_block = 0, cap_block = 0, capacity = 0, n = 0, nb = 0, nq = 0;
	std::span<const int> weights;
	std::span<const int> values;
	DpTable &dp;
	Graph g;

	void add_overlapping_blocks(const GraphTile &tile, std::size_t item, std::vector<int> &preds) const;

  public:
	DAG(std::span<const int> weights, std::span<const int> values, DpTable &dp, int capacity, int item_block,
		int cap_block)
		: item_block(item_block), cap_block(cap_block), capacity(capacity), n(static_cast<int>(weights.size())),
		  nb((n + item_block - 1) / item_block), nq((capacity + cap_block) / cap_block), weights(weights),
		  values(values), dp(dp), g(Graph(nb * nq))
	{
	}
	DAG &generate_vertexes();
	DAG &find_dependencies();

	GraphTile &get_tile(int b, int q)
	{
		return g[static_cast<std::size_t>(b) * nq + q];
	}

	const GraphTile &get_tile(int b, int q) const
	{
		return g[static_cast<std::size_t>(b) * nq + q];
	}

	DpTable &dp_table() const
	{
		return dp;
	}

	int capacity_value() const
	{
		return capacity;
	}

	std::span<const int> weights_view() const
	{
		return weights;
	}

	std::span<const int> values_view() const
	{
		return values;
	}

	Graph &graph()
	{
		return g;
	}

	const Graph &graph() const
	{
		return g;
	}

	/// Longest-path levels of the graph, as one bucket of tile references per
	/// level, together with the graph statistics they imply.
	DAGLevelView as_levels();

	/// All transitive successors of `tile`, excluding the tile itself.
	DAGPathView get_dependency_chain(GraphTile &tile);

	Graph release_graph()
	{
		return std::move(g);
	}
};

/**
 * @brief Build the tile dependency DAG over the (item_block x cap_block) grid.
 *
 * Vertices are created in row-major order, so the vertex descriptor of tile
 * (b, q) is `b * nq + q` (where `nq` is the number of capacity blocks). Each
 * vertex carries its GraphTile geometry. Edges encode the dependencies a tile
 * needs before it can be computed; each (source, target) pair appears once.
 *
 * @param weights  item weights (size n)
 * @param values  item values (size n)
 * @param dp      shared DP arena used by GraphTile::compute
 * @param capacity knapsack capacity
 * @param item_block items per tile row
 * @param cap_block  capacities per tile column
 * @return the built DAG
 */
DAG build_graph(const std::vector<int> &weights, const std::vector<int> &values, DpTable &dp, int capacity,
				int item_block, int cap_block);

/**
 * @brief Fill every tile's window of the shared DP arena in level order and
 * recover the optimal solution.
 *
 * @param dag the DAG built by build_graph
 * @return the optimal items, value and weight
 */
KnapsackSolution solve_dag(DAG &dag);

/**
 * @brief Rebuild the optimal item set from the shared arena once every tile
 * has written its window.
 *
 * @param dag the DAG whose arena holds the filled DP table
 * @return the optimal items, value and weight
 */
KnapsackSolution reconstruct_solution(DAG &dag);

/**
 * @brief Fill every tile's window with a ready-queue scheduler and recover the
 * optimal solution.
 *
 * The main thread seeds the source tiles (in-degree zero, scanned in
 * row-major vertex order), then OpenMP workers repeatedly claim ready tiles,
 * compute them, and release their successors. A tile becomes ready when its
 * last predecessor completes.
 *
 * @param dag the DAG built by build_graph
 * @return the optimal items, value and weight
 */
KnapsackSolution solve_dag_path(DAG &dag);

/**
 * @brief Return the level view of the most recently solved DAG.
 *
 * Populated by knapsackdpdag() once per top-level call; safe to call from the
 * single-threaded CLI benchmark. Use `get_dag_stats()` on the returned view for
 * the tiles/edges/levels/frontier summary.
 */
const DAGLevelView &last_dag_view();
