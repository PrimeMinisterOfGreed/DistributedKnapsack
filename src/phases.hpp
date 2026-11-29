#pragma once
#include <boost/accumulators/accumulators.hpp>
#include <boost/accumulators/statistics.hpp>
#include <chrono>
#include <cstddef>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

#ifdef _OPENMP
#include <omp.h>
#endif

#ifndef ENABLE_TIMERS
#define ENABLE_TIMERS 0
#endif

/**
 * @file phases.hpp
 * @brief Wall-clock instrumentation of the solvers.
 *
 * `PhaseTimes` is a pure name -> phase-record register. The records own their
 * timing data:
 *  - `ScopedPhase` is a one-shot phase record used by the coarse serial
 *    phases.
 *  - `OpenMPScopedPhase` accumulates samples from repeated OpenMP phases
 *    (per item, per level, per row).
 *
 * `PhaseTimer<PhaseT>` is the stack RAII guard. It obtains/creates the
 * persistent record, starts the clock, and records the elapsed time on
 * destruction. The records stay alive in `PhaseTimes` until `clear()`, so
 * `PhaseTimes::as_json()` can ask each record to serialize itself.
 *
 * With `ENABLE_TIMERS=0`, `OpenMPScopedPhase::should_record()` is false and
 * `OpenMPScopedPhaseTimer` is an inert guard.
 */
/// Aggregated statistics for one phase. `min`, `max` and `mean` are
/// milliseconds and `variance` is milliseconds squared, matching the
/// historical `time_sections` schema.
struct TimeSection
{
	double min{0.0};
	double max{0.0};
	double mean{0.0};
	double variance{0.0};
	std::size_t count{0};
};

/** @brief Persistent record for a one-shot serial phase. */
class ScopedPhase
{
  public:
	explicit ScopedPhase(std::string_view name) : name_(name)
	{
	}

	virtual ~ScopedPhase() = default;

	ScopedPhase(const ScopedPhase &) = delete;
	ScopedPhase &operator=(const ScopedPhase &) = delete;

	static bool should_record()
	{
		return true;
	}

	virtual void add(double seconds)
	{
		seconds_ = seconds;
		recorded_ = true;
	}

	virtual TimeSection stats() const;
	virtual double mean_seconds() const;
	virtual std::string as_json() const;

	virtual std::string_view type_name() const
	{
		return "ScopedPhase";
	}

	const std::string &name() const
	{
		return name_;
	}

  protected:
	static std::string format_section_json(std::string_view type, const TimeSection &section);

	std::string name_;
	double seconds_{0.0};
	bool recorded_{false};
};

/** @brief Persistent record for an OpenMP-aware, potentially repeated phase. */
class OpenMPScopedPhase : public ScopedPhase
{
  public:
	using sink_type = boost::accumulators::accumulator_set<
		double, boost::accumulators::stats<boost::accumulators::tag::count, boost::accumulators::tag::mean,
										   boost::accumulators::tag::min, boost::accumulators::tag::max,
										   boost::accumulators::tag::variance>>;

	explicit OpenMPScopedPhase(std::string_view name) : ScopedPhase(name)
	{
	}

	static bool should_record()
	{
#if !ENABLE_TIMERS
		return false;
#elif defined(_OPENMP)
		return !omp_in_parallel() || omp_get_thread_num() == 0;
#else
		return true;
#endif
	}

	void add(double seconds) override
	{
		sink_(seconds);
	}

	TimeSection stats() const override;
	double mean_seconds() const override;
	std::string as_json() const override;

	std::string_view type_name() const override
	{
		return "OpenMPScopedPhase";
	}

  private:
	sink_type sink_;
};

/** @brief Pure register of persistent phase records. */
class PhaseTimes
{
  public:
	static PhaseTimes &instance();

	template <typename PhaseT> ScopedPhase &get_or_create(std::string_view name);

	/// Serializes all registered phases as a JSON object keyed by phase name.
	/// Each inner object starts with its `"type"` field followed by the
	/// aggregated statistics.
	std::string as_json() const;

	TimeSection get_section(std::string_view name) const;
	std::unordered_map<std::string, TimeSection> get_all_sections() const;

	/// One mean per phase, in seconds and first-registration order. This keeps
	/// the `phases` JSON field compatible with its historical scalar schema.
	std::vector<std::pair<std::string, double>> get() const;

	void clear();

  private:
	mutable std::mutex mutex_;
	std::map<std::string, std::unique_ptr<ScopedPhase>, std::less<>> phases_;
	std::vector<std::string> order_;
};

template <typename PhaseT> ScopedPhase &PhaseTimes::get_or_create(std::string_view name)
{
	std::lock_guard lock(mutex_);
	auto it = phases_.find(name);
	if (it != phases_.end())
		return *it->second;

	auto phase = std::make_unique<PhaseT>(name);
	ScopedPhase *raw = phase.get();
	order_.emplace_back(raw->name());
	phases_.emplace(raw->name(), std::move(phase));
	return *raw;
}

/**
 * @brief Stack RAII guard that records into the persistent phase record.
 *
 * `PhaseT::should_record()` is evaluated before registration, so an OpenMP
 * timer constructed by a non-first thread does not create a record and does
 * not read the clock.
 */
template <typename PhaseT> class PhaseTimer
{
  public:
	explicit PhaseTimer(std::string_view name)
	{
		if (PhaseT::should_record())
		{
			phase_ = &PhaseTimes::instance().get_or_create<PhaseT>(name);
			start_ = std::chrono::steady_clock::now();
		}
	}

	~PhaseTimer()
	{
		if (phase_)
			phase_->add(std::chrono::duration<double>(std::chrono::steady_clock::now() - start_).count());
	}

	PhaseTimer(const PhaseTimer &) = delete;
	PhaseTimer &operator=(const PhaseTimer &) = delete;

	std::string as_json() const
	{
		return phase_ ? phase_->as_json() : "{}";
	}

  private:
	ScopedPhase *phase_ = nullptr;
	std::chrono::steady_clock::time_point start_{};
};

using ScopedPhaseTimer = PhaseTimer<ScopedPhase>;
using OpenMPScopedPhaseTimer = PhaseTimer<OpenMPScopedPhase>;
