#pragma once
#include "knapsack.hpp"
#include <Eigen/Core>
#include <cstdint>
#include <span>
#include <utility>

using table = Eigen::Matrix<int, Eigen::Dynamic, Eigen::Dynamic, Eigen::RowMajor>;

struct DpTable : table
{
	/// Splits `cols` capacity columns into `nt` contiguous slices and returns
	/// the half-open range owned by thread `tid`.
	std::pair<std::int64_t, std::int64_t> capacity_slice(std::int64_t cols, int tid, int nt) const;

	/// Recovers the indices of the items selected in the optimal solution by
	/// walking the filled table backwards from `(n, capacity)`.
	std::vector<int> reconstruct_items(std::span<const int> weights, std::span<const int> values, int capacity) const;

	/**
	 * Initializes the DP table before the compute phase (see FirstTouchMode).
	 *
	 * `compute` writes every cell of rows 1..n before any of them is read: the
	 * classic solver fills its whole capacity slice of row i and the barrier at
	 * the end of the row publishes it to the next one; the DAG solver writes
	 * every cell of a tile before its successors read it. Rows 1..n therefore
	 * need no initialization; only row 0 is a real base case.
	 *
	 * - Full: zeroes the whole table with the compute partition. It is the A/B
	 *   baseline: the zeroing doubles as first touch, but it also writes
	 *   n * (capacity + 1) ints of dead data.
	 * - Prefault: zeroes row 0, then writes one byte per page of the whole
	 *   allocation. The extra stores pre-fault the pages outside `compute`, so
	 *   the kernel runs on resident memory; rows 1..n are still fully
	 *   overwritten by the kernel. The store (not a load) matters: a load would
	 *   map the shared zero page and the first real store would fault again.
	 * - Row0: zeroes row 0 only. The page faults are deliberately left inside
	 *   `compute`, which is the measurement this mode exists for.
	 */
	void initialize(FirstTouchMode mode);

  private:
	/// System page size, with a conservative fallback when sysconf fails.
	static std::int64_t page_size();

	inline void initialize_full(int n, std::int64_t cols);
	inline void initialize_prefault(int n, std::int64_t cols);
	inline void initialize_row0(std::int64_t cols);
};
