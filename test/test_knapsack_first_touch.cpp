#include "Knapsack/knapsack.hpp"
#include <algorithm>
#include <cstdint>
#include <iterator>
#include <omp.h>
#include <random>
#include <string>
#include <utility>
#include <vector>
#include <gtest/gtest.h>

namespace
{
/// Optimal 0/1 knapsack value by exhaustive enumeration. Only for n <= 20.
int brute_force_best_value(const std::vector<int> &weights, const std::vector<int> &values, int capacity)
{
	const int n = static_cast<int>(weights.size());
	int best = 0;
	const std::uint64_t subsets = std::uint64_t{1} << n;
	for (std::uint64_t mask = 0; mask < subsets; ++mask)
	{
		int weight = 0;
		int value = 0;
		for (int i = 0; i < n; ++i)
		{
			if ((mask & (std::uint64_t{1} << i)) != 0)
			{
				weight += weights[i];
				value += values[i];
			}
		}
		if (weight <= capacity)
			best = std::max(best, value);
	}
	return best;
}

struct NamedMode
{
	FirstTouchMode mode;
	const char *name;
};

constexpr NamedMode kModes[] = {{FirstTouchMode::Full, "full"},
								{FirstTouchMode::Prefault, "prefault"},
								{FirstTouchMode::Row0, "row0"}};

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

struct Instance
{
	std::vector<int> weights;
	std::vector<int> values;
	int capacity;
};

/// Runs the three modes on `instance`, checks them against each other and
/// returns the shared solution (profit, weight and items must be identical:
/// the modes only change how the table is brought into memory, not its
/// contents after `compute`).
KnapsackSolution expect_modes_agree(const Instance &instance, const std::string &context)
{
	KnapsackSolution reference;
	for (std::size_t m = 0; m < std::size(kModes); ++m)
	{
		const auto sol = knapsackdp(instance.weights, instance.values, instance.capacity, kModes[m].mode);
		EXPECT_LE(sol.totalWeight, instance.capacity) << context << " mode=" << kModes[m].name;
		if (m == 0)
		{
			reference = sol;
		}
		else
		{
			EXPECT_EQ(sol.totalValue, reference.totalValue) << context << " mode=" << kModes[m].name;
			EXPECT_EQ(sol.totalWeight, reference.totalWeight) << context << " mode=" << kModes[m].name;
			EXPECT_EQ(sol.items, reference.items) << context << " mode=" << kModes[m].name;
		}
	}
	return reference;
}
} // namespace

// Brute-force reference on random instances: all three first-touch modes must
// find the optimum, and must agree with each other cell for cell (the DP table
// content after `compute` must not depend on the initialization strategy).
TEST(KnapsackFirstTouch, MatchesBruteForceOnRandomInstances)
{
	std::mt19937 rng(20261127);
	std::uniform_int_distribution<int> weight_dist(1, 25);
	std::uniform_int_distribution<int> value_dist(1, 40);

	for (int trial = 0; trial < 12; ++trial)
	{
		// A few full-size (n = 20) instances, then smaller random sizes.
		const int n = trial < 4 ? 20 : 1 + static_cast<int>(rng() % 18);
		const int capacity = 1 + static_cast<int>(rng() % 120);
		Instance instance{{}, {}, capacity};
		instance.weights.resize(static_cast<std::size_t>(n));
		instance.values.resize(static_cast<std::size_t>(n));
		for (int i = 0; i < n; ++i)
		{
			instance.weights[static_cast<std::size_t>(i)] = weight_dist(rng);
			instance.values[static_cast<std::size_t>(i)] = value_dist(rng);
		}

		const int best = brute_force_best_value(instance.weights, instance.values, capacity);
		const auto solution = expect_modes_agree(instance, "trial=" + std::to_string(trial));
		EXPECT_EQ(solution.totalValue, best) << "trial=" << trial << " capacity=" << capacity;
	}
}

// Multi-thread check: fixing the table contents, the modes must yield the same
// answer as the one-thread reference for every thread count, repeated to give
// a race a chance to show up (the solver has an implicit barrier between
// first_touch and compute and an explicit one between DP rows).
TEST(KnapsackFirstTouch, MultiThreadMatchesSerialReference)
{
	std::vector<Instance> instances;
	std::mt19937 rng(777);
	std::uniform_int_distribution<int> weight_dist(1, 60);
	std::uniform_int_distribution<int> value_dist(1, 100);
	for (int c = 0; c < 4; ++c)
	{
		const int n = 20 + static_cast<int>(rng() % 60);
		Instance instance{{}, {}, 50 + static_cast<int>(rng() % 500)};
		instance.weights.resize(static_cast<std::size_t>(n));
		instance.values.resize(static_cast<std::size_t>(n));
		for (int i = 0; i < n; ++i)
		{
			instance.weights[static_cast<std::size_t>(i)] = weight_dist(rng);
			instance.values[static_cast<std::size_t>(i)] = value_dist(rng);
		}
		instances.push_back(std::move(instance));
	}

	std::vector<KnapsackSolution> reference;
	{
		ScopedOmpThreads serial(1);
		for (const auto &instance : instances)
			reference.push_back(
				knapsackdp(instance.weights, instance.values, instance.capacity, FirstTouchMode::Prefault));
	}

	for (int threads : {1, 2, 4, 8, 16, 32})
	{
		ScopedOmpThreads guard(threads);
		for (int rep = 0; rep < 3; ++rep)
		{
			for (std::size_t c = 0; c < instances.size(); ++c)
			{
				for (const auto &[mode, name] : kModes)
				{
					const auto sol =
						knapsackdp(instances[c].weights, instances[c].values, instances[c].capacity, mode);
					EXPECT_EQ(sol.totalValue, reference[c].totalValue)
						<< "threads=" << threads << " rep=" << rep << " case=" << c << " mode=" << name;
					EXPECT_EQ(sol.totalWeight, reference[c].totalWeight)
						<< "threads=" << threads << " rep=" << rep << " case=" << c << " mode=" << name;
				}
			}
		}
	}
}

// Edge cases: empty instance, zero capacity, capacity below the smallest
// weight, capacity equal to the sum of the weights, a single item, zero
// weights and zero values. Zero-weight items are supported: the DP considers
// them exactly once per row, and the backtracking includes them at most once.
TEST(KnapsackFirstTouch, EdgeCases)
{
	struct NamedInstance
	{
		const char *name;
		Instance instance;
	};

	const std::vector<NamedInstance> cases = {
		{"n=0", {{}, {}, 10}},
		{"capacity=0", {{1, 2, 3}, {5, 6, 7}, 0}},
		{"capacity<min_weight", {{7, 9, 12}, {10, 20, 30}, 5}},
		{"capacity=sum_weights", {{1, 2, 3, 4}, {1, 6, 10, 16}, 10}},
		{"capacity>sum_weights", {{1, 2, 3, 4}, {1, 6, 10, 16}, 40}},
		{"single_item_fits", {{5}, {9}, 5}},
		{"single_item_too_heavy", {{5}, {9}, 4}},
		{"zero_weights", {{0, 0, 3, 4}, {5, 7, 10, 16}, 7}},
		{"zero_values", {{2, 3, 4}, {0, 0, 0}, 6}},
		{"zero_weight_zero_value", {{0, 2}, {0, 5}, 2}},
	};

	for (const auto &[name, instance] : cases)
	{
		const int best = brute_force_best_value(instance.weights, instance.values, instance.capacity);
		const auto solution = expect_modes_agree(instance, name);
		EXPECT_EQ(solution.totalValue, best) << "case=" << name;
	}
}
