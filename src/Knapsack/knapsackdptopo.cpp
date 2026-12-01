#include "knapsackdpdag_impl.hpp"
#include "phases.hpp"
#include <atomic>
#include <boost/lockfree/queue.hpp>
#include <cstddef>
#include <omp.h>
#include <thread>
#include <vector>

namespace
{
/// Shared state of the ready-queue DAG scheduler.
///
/// Workers first seed their share of the source tiles, then claim ready tiles
/// and release their successors. The ready queue is a lock-free MPMC queue;
/// `visited` guarantees every tile is pushed exactly once.
struct PathScheduler
{
	DAG &dag;
	Graph &g;
	// in-degree are incoming edges in the graph, so they are the predecessor
	std::vector<std::atomic<std::size_t>> indeg;
	std::vector<std::atomic<bool>> visited;
	boost::lockfree::queue<std::size_t> ready;
	std::atomic<std::size_t> remaining;

	explicit PathScheduler(DAG &dag)
		: dag(dag), g(dag.graph()), indeg(boost::num_vertices(g)), visited(boost::num_vertices(g)),
		  ready(boost::num_vertices(g)), // variable-sized queue
		  remaining(boost::num_vertices(g))
	{
		for (std::size_t v = 0; v < indeg.size(); ++v)
		{
			indeg[v].store(boost::in_degree(v, g), std::memory_order_relaxed);
			visited[v].store(false, std::memory_order_relaxed);
		}
	}

	bool try_push(std::size_t v)
	{
		if (visited[v].exchange(true, std::memory_order_acq_rel))
			return false; // already queued
		ready.push(v); // unbounded queue: always succeeds
		return true;
	}

	bool pop(std::size_t &v)
	{
		return ready.pop(v); // false when the queue is empty for now
	}
};

/// Worker thread: seeds its share of the source tiles, then claims ready tiles,
/// computes them and releases their successors.
void worker(PathScheduler &scheduler, std::size_t begin, std::size_t end)
{
	DAG &dag = scheduler.dag;
	Graph &g = scheduler.g;

	for (std::size_t v = begin; v < end; ++v)
		if (scheduler.indeg[v].load(std::memory_order_relaxed) == 0)
			scheduler.try_push(v);

	while (scheduler.remaining.load(std::memory_order_acquire) > 0)
	{
		std::size_t v = 0;
		if (!scheduler.pop(v))
		{
			std::this_thread::yield(); // queue temporarily empty
			continue;
		}

		g[v].compute(dag);

		for (auto e : boost::make_iterator_range(boost::out_edges(v, g)))
		{
			const auto u = boost::target(e, g);
			// The worker that drops the count to zero pushes the tile.
			if (scheduler.indeg[u].fetch_sub(1, std::memory_order_acq_rel) == 1)
				scheduler.try_push(u);
		}

		scheduler.remaining.fetch_sub(1, std::memory_order_acq_rel);
	}
}
} // namespace

KnapsackSolution solve_dag_path(DAG &dag)
{
	if (boost::num_vertices(dag.graph()) == 0)
		return reconstruct_solution(dag);

	PathScheduler scheduler(dag);
	const std::size_t V = scheduler.indeg.size();

	OpenMPScopedPhaseTimer solvePhase("Dag Path Solve");
	const int threads = omp_get_max_threads();
	std::vector<std::thread> workers;
	workers.reserve(static_cast<std::size_t>(threads));
	for (int i = 0; i < threads; ++i)
	{
		const std::size_t begin = V * static_cast<std::size_t>(i) / static_cast<std::size_t>(threads);
		const std::size_t end = V * static_cast<std::size_t>(i + 1) / static_cast<std::size_t>(threads);
		workers.emplace_back([&scheduler, begin, end] { worker(scheduler, begin, end); });
	}
	for (auto &wk : workers)
		wk.join();

	return reconstruct_solution(dag);
}
