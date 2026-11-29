#include "dp_table.hpp"
#include "knapsack.hpp"
#include "phases.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <omp.h>
#include <optional>
#include <print>

KnapsackSolution knapsackdp(const std::vector<int> &weights, const std::vector<int> &values, int capacity,
							FirstTouchMode first_touch)
{
	PhaseTimes::instance().clear();
	int n = weights.size();
	const std::int64_t cols = static_cast<std::int64_t>(capacity) + 1;

	DpTable dp{};
	{
		// No serial setZero(): the table is first-touched in parallel below.
		ScopedPhaseTimer phase("alloc");
		dp.resize(n + 1, cols);
	}
	{
		// first_touch stays a separate parallel region from `compute`: the
		// implicit barrier at its end guarantees that row 0 is visible to the
		// kernel (no extra barrier is needed, none is added).
		ScopedPhaseTimer phase("first_touch");
		dp.initialize(first_touch);
	}

	// Build the dp table
	{
		ScopedPhaseTimer phase("compute");
		OpenMPScopedPhaseTimer computePhase("KnapsackDP::Compute");
#pragma omp parallel
		{
			const int tid = omp_get_thread_num();
			const int nt = omp_get_num_threads();
			// The same slice for every row, so a thread always touches the same
			// columns (first-touch placement stays valid for the whole run).
			const auto [begin, end] = dp.capacity_slice(cols, tid, nt);

			for (int i = 1; i <= n; ++i)
			{
				// Scope the timers so they stop before the row barrier, as the
				// old END_BLOCK calls did.
				{
					OpenMPScopedPhaseTimer itemPhase("KnapsackDP::ComputeItem");
					OpenMPScopedPhaseTimer threadBlockPhase("KnapsackDP::ComputeThreadBlock");
					const int wi = weights[i - 1];
					const int vi = values[i - 1];
					const int *prev = dp.row(i - 1).data();
					int *cur = dp.row(i).data();
					for (std::int64_t w = begin; w < end; ++w)
					{
						if (wi <= w)
						{
							cur[w] = std::max(prev[w], prev[w - wi] + vi);
						}
						else
						{
							cur[w] = prev[w];
						}
					}
				}
				// Row i+1 reads row i at arbitrary columns w - w_{i+1}: every slice of
				// row i must be complete before anyone starts the next row.
#pragma omp barrier
			}
		}
	}

	ScopedPhaseTimer phase("backtrack");
	// Backtrack to find the items included in the knapsack
	const std::vector<int> includedItems = dp.reconstruct_items(weights, values, capacity);
	int totalWeight = 0;
	for (const int idx : includedItems)
		totalWeight += weights[static_cast<std::size_t>(idx)];

	return {includedItems, dp(n, capacity), totalWeight};
}

KnapsackSolution knapsackdp(const std::vector<int> &weights, const std::vector<int> &values, int capacity)
{
	// Prefault is the default: Full zeroes rows that `compute` overwrites
	// anyway (the dominant cost at large n), while Row0 only moves the page
	// faults into `compute` instead of removing them.
	return knapsackdp(weights, values, capacity, FirstTouchMode::Prefault);
}
