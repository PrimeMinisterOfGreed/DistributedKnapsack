#include "knapsackdpdag_impl.hpp"
#include "phases.hpp"
#include <atomic>
#include <boost/lockfree/queue.hpp>
#include <cstddef>
#include <thread>
#include <vector>

namespace
{
/// Shared state of the ready-queue DAG scheduler.
///
/// `explorer` seeds the sources, `worker` (one call per OpenMP thread) claims
/// ready tiles and releases their successors. The ready queue is a lock-free
/// MPMC queue; every tile is pushed exactly once.
struct PathScheduler
{
	DAG &dag;
	Graph &g;
	std::vector<std::atomic<int>> indeg;
	boost::lockfree::queue<int> ready;
	std::atomic<int> remaining;

	explicit PathScheduler(DAG &dag)
		: dag(dag), g(dag.graph()), indeg(boost::num_vertices(g)),
		  ready(static_cast<std::size_t>(boost::num_vertices(g))), // variable-sized queue
		  remaining(static_cast<int>(boost::num_vertices(g)))
	{
		for (std::size_t v = 0; v < indeg.size(); ++v)
			indeg[v].store(static_cast<int>(boost::in_degree(v, g)), std::memory_order_relaxed);
	}

	void push(int v)
	{
		ready.push(v); // unbounded queue: always succeeds
	}

	int pop()
	{
		int v = -1;
		if (!ready.pop(v))
			return -1; // queue empty for now
		return v;
	}
};

/// Main thread: seed the source tiles into the ready queue.
///
/// Vertices are created in row-major tile order and every edge points from a
/// lower to a higher descriptor, so scanning the descriptors is already a
/// topological order: no explicit sort is needed.
void explorer(PathScheduler &scheduler)
{
	const std::size_t V = scheduler.indeg.size();
	for (std::size_t v = 0; v < V; ++v)
		if (scheduler.indeg[v].load(std::memory_order_relaxed) == 0)
			scheduler.push(static_cast<int>(v));
}

/// Worker thread: claim ready tiles, compute them and release their successors.
void worker(PathScheduler &scheduler)
{
	DAG &dag = scheduler.dag;
	Graph &g = scheduler.g;

	while (true)
	{
		if (scheduler.remaining.load(std::memory_order_acquire) == 0)
			break; // every tile computed

		const int v = scheduler.pop();
		if (v < 0)
		{
			std::this_thread::yield(); // queue temporarily empty
			continue;
		}

		g[static_cast<std::size_t>(v)].compute(dag);

		for (auto e : boost::make_iterator_range(boost::out_edges(static_cast<Graph::vertex_descriptor>(v), g)))
		{
			const int u = static_cast<int>(boost::target(e, g));
			// The worker that drops the count to zero pushes the tile.
			if (scheduler.indeg[u].fetch_sub(1, std::memory_order_acq_rel) == 1)
				scheduler.push(u);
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
	explorer(scheduler);

	{
		OpenMPScopedPhaseTimer solvePhase("Dag Path Solve");
#pragma omp parallel
		worker(scheduler);
	}

	return reconstruct_solution(dag);
}
