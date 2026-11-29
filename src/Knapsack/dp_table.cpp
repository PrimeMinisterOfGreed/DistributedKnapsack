#include "dp_table.hpp"
#include <algorithm>
#include <cstdint>
#include <omp.h>
#include <unistd.h>

std::pair<std::int64_t, std::int64_t> DpTable::capacity_slice(std::int64_t cols, int tid, int nt) const
{
	const std::int64_t base = cols / nt;
	const std::int64_t rem = cols % nt;
	const std::int64_t begin = static_cast<std::int64_t>(tid) * base + std::min<std::int64_t>(tid, rem);
	const std::int64_t len = base + (tid < rem ? 1 : 0);
	return {begin, begin + len};
}

std::vector<int> DpTable::reconstruct_items(std::span<const int> weights, std::span<const int> values,
											int capacity) const
{
	const int n = static_cast<int>(weights.size());

	std::vector<int> items;
	int w = capacity;
	int totalValue = (*this)(n, capacity);
	for (int i = n; i > 0 && totalValue > 0; --i)
	{
		if (totalValue != (*this)(i - 1, w))
		{
			items.push_back(i - 1);
			totalValue -= values[static_cast<std::size_t>(i - 1)];
			w -= weights[static_cast<std::size_t>(i - 1)];
		}
	}
	return items;
}

std::int64_t DpTable::page_size()
{
	const long ps = sysconf(_SC_PAGESIZE);
	return ps > 0 ? static_cast<std::int64_t>(ps) : 4096;
}

void DpTable::initialize(FirstTouchMode mode)
{
	const int n = static_cast<int>(rows()) - 1;
	const std::int64_t cols = static_cast<std::int64_t>(this->cols());

	switch (mode)
	{
	case FirstTouchMode::Full:
		initialize_full(n, cols);
		break;
	case FirstTouchMode::Prefault:
		initialize_prefault(n, cols);
		break;
	case FirstTouchMode::Row0:
		initialize_row0(cols);
		break;
	}
}

inline void DpTable::initialize_full(int n, std::int64_t cols)
{
	// Parallel first touch with the compute partition: every page is placed
	// on the NUMA node of the thread that will compute it.
#pragma omp parallel
	{
		const auto [begin, end] = capacity_slice(cols, omp_get_thread_num(), omp_get_num_threads());
		for (int i = 0; i <= n; ++i)
		{
			int *row = this->row(i).data();
			for (std::int64_t w = begin; w < end; ++w)
				row[w] = 0;
		}
	}
}

inline void DpTable::initialize_prefault(int n, std::int64_t cols)
{
	int *row0 = this->row(0).data();
#pragma omp parallel for schedule(static)
	for (std::int64_t w = 0; w < cols; ++w)
		row0[w] = 0;

	// One store per page, strictly inside [base, base + bytes) of the
	// allocation: no access past the end of the Eigen buffer.
	const std::int64_t bytes = (static_cast<std::int64_t>(n) + 1) * cols * static_cast<std::int64_t>(sizeof(int));
	const std::int64_t step = page_size();
	volatile char *base = reinterpret_cast<volatile char *>(data());
#pragma omp parallel for schedule(static)
	for (std::int64_t offset = 0; offset < bytes; offset += step)
		base[offset] = 0;
}

inline void DpTable::initialize_row0(std::int64_t cols)
{
	int *row0 = this->row(0).data();
#pragma omp parallel for schedule(static)
	for (std::int64_t w = 0; w < cols; ++w)
		row0[w] = 0;
}
