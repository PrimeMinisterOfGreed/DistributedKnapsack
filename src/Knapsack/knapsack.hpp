#pragma once
#include <boost/graph/adjacency_list.hpp>
#include <optional>
#include <vector>
struct KnapsackSolution
{
	std::vector<int> items; // Indices of items included in the knapsack
	int totalValue;			// Total value of the included items
	int totalWeight;		// Total weight of the included items
};

/// Strategy used to initialize (and first-touch) the DP table shared by
/// knapsackdp and knapsackdpdag.
///
/// The DP table is (n + 1) x (capacity + 1) ints and can be tens of GB. Only
/// row 0 must be zeroed before the kernel: rows 1..n are fully overwritten by
/// the compute phase. The three modes differ in where the page faults are paid
/// and are kept as an A/B switch for the memory-management experiment.
enum class FirstTouchMode
{
	Full,	  //!< Zero every row with the compute partition (old behaviour).
	Prefault, //!< Zero row 0, then pre-touch one byte per page of the whole table.
	Row0,	  //!< Zero row 0 only: page faults are paid inside `compute`.
};

/// Scheduler used to execute the tile-dependency DAG.
enum class DagScheduler
{
	Levelized,	 //!< Static longest-path levels, one OpenMP parallel-for per level.
	Scheduled,	 //!< Ready-queue topological scheduler (no per-level barriers).
	Auto,		 //!< Resolve from KNAPSACK_DAG_PATH; levelized when unset.
};

KnapsackSolution knapsackdp(const std::vector<int> &weights, const std::vector<int> &values, int capacity,
							FirstTouchMode first_touch);
KnapsackSolution knapsackdp(const std::vector<int> &weights, const std::vector<int> &values, int capacity);
std::optional<KnapsackSolution> knapsackcopasequential(const std::vector<int> &weights, const std::vector<int> &values,
													   int capacity);

std::optional<KnapsackSolution> knapsackcopa(const std::vector<int> &weights, const std::vector<int> &values,
											 int capacity);

/// Solves 0/1 knapsack with the tile-DAG DP. The DP table is a single
/// (n + 1) x (capacity + 1) row-major arena (`first_touch` selects how it is
/// brought into memory, exactly as in knapsackdp); the graph only describes
/// tile windows into that arena.
///
/// `scheduler` selects how the tile graph is executed: `Levelized` runs one
/// OpenMP parallel-for per longest-path level; `Scheduled` uses the ready-queue
/// topological scheduler. `Auto` keeps the legacy behaviour of reading
/// `KNAPSACK_DAG_PATH` (unset/"0" = levelized, any other value = scheduled).
KnapsackSolution knapsackdpdag(const std::vector<int> &weights, const std::vector<int> &values, int capacity,
							   int item_block = 10, int cap_block = 0,
							   FirstTouchMode first_touch = FirstTouchMode::Prefault,
							   DagScheduler scheduler = DagScheduler::Auto);
