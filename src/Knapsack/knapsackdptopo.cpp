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
/// `explorer` is the only producer of ready tiles: it seeds the sources,
/// consumes completed tiles and releases their successors. Workers only
/// consume ready tiles and report completion.
struct PathScheduler
{
	DAG &dag;
	Graph &g;
	std::vector<int> indeg; // only explorer mutates this after construction
	boost::lockfree::queue<int> ready;	   // explorer -> workers
	boost::lockfree::queue<int> completed; // workers -> explorer
	std::atomic<int> remaining;

	explicit PathScheduler(DAG &dag)
		: dag(dag), g(dag.graph()), indeg(boost::num_vertices(g)),
		  ready(static_cast<std::size_t>(boost::num_vertices(g))), // variable-sized queue
		  completed(static_cast<std::size_t>(boost::num_vertices(g))), remaining(static_cast<int>(boost::num_vertices(g)))
	{
		for (std::size_t v = 0; v < indeg.size(); ++v)
			indeg[v] = static_cast<int>(boost::in_degree(v, g));
	}

	void push_ready(int v)
	{
		ready.push(v); // unbounded queue: always succeeds
	}

	void push_completed(int v)
	{
		completed.push(v); // unbounded queue: always succeeds
	}

	int pop_ready()
	{
		int v = -1;
		if (!ready.pop(v))
			return -1; // queue empty for now
		return v;
	}

	int pop_completed()
	{
		int v = -1;
		if (!completed.pop(v))
			return -1; // queue empty for now
		return v;
	}
};

/// Explorer thread: seed the source tiles, then turn completions into new ready
/// tiles. It is the only thread that reads or mutates `indeg` and the only
/// producer of the ready queue.
void explorer(PathScheduler &scheduler)
{
	Graph &g = scheduler.g;
	const std::size_t V = scheduler.indeg.size();

	// Workers never touch indeg, so the initial indegrees stay stable while
	// this scan runs: every source is pushed exactly once.
	for (std::size_t v = 0; v < V; ++v)
		if (scheduler.indeg[v] == 0)
			scheduler.push_ready(static_cast<int>(v));

	while (scheduler.remaining.load(std::memory_order_acquire) > 0)
	{
		const int v = scheduler.pop_completed();
		if (v < 0)
		{
			std::this_thread::yield(); // queue temporarily empty
			continue;
		}

		for (auto e : boost::make_iterator_range(boost::out_edges(static_cast<Graph::vertex_descriptor>(v), g)))
		{
			const int u = static_cast<int>(boost::target(e, g));
			// The explorer is the only writer, so a plain decrement is enough.
			if (--scheduler.indeg[u] == 0)
				scheduler.push_ready(u);
		}

		scheduler.remaining.fetch_sub(1, std::memory_order_acq_rel);
	}
}

/// Worker thread: consume ready tiles, compute them and report completion.
/// It never updates `indeg` or pushes new ready tiles.
void worker(PathScheduler &scheduler)
{
	DAG &dag = scheduler.dag;
	Graph &g = scheduler.g;

	while (scheduler.remaining.load(std::memory_order_acquire) > 0)
	{
		const int v = scheduler.pop_ready();
		if (v < 0)
		{
			std::this_thread::yield(); // queue temporarily empty
			continue;
		}

		g[static_cast<std::size_t>(v)].compute(dag);
		scheduler.push_completed(v);
	}
}
} // namespace

KnapsackSolution solve_dag_path(DAG &dag)
{
	if (boost::num_vertices(dag.graph()) == 0)
		return reconstruct_solution(dag);

	PathScheduler scheduler(dag);

	OpenMPScopedPhaseTimer solvePhase("Dag Path Solve");
	auto explore_thread = std::thread([&scheduler] { explorer(scheduler); });

	const int threads = omp_get_max_threads();
	std::vector<std::thread> workers;
	workers.reserve(static_cast<std::size_t>(threads));
	for (int i = 0; i < threads; ++i)
		workers.emplace_back([&scheduler] { worker(scheduler); });

	explore_thread.join();
	for (auto &wk : workers)
		wk.join();

	return reconstruct_solution(dag);
}
