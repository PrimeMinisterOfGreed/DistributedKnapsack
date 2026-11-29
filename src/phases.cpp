#include "phases.hpp"

#include <fmt/format.h>

namespace
{
std::string escape_json(std::string_view value)
{
	std::string out;
	out.reserve(value.size());
	for (const char c : value)
	{
		switch (c)
		{
		case '"':
			out += "\\\"";
			break;
		case '\\':
			out += "\\\\";
			break;
		case '\n':
			out += "\\n";
			break;
		case '\r':
			out += "\\r";
			break;
		case '\t':
			out += "\\t";
			break;
		default:
			out += c;
		}
	}
	return out;
}
} // namespace

TimeSection ScopedPhase::stats() const
{
	TimeSection result;
	if (!recorded_)
		return result;

	constexpr double seconds_to_ms = 1000.0;
	const double ms = seconds_ * seconds_to_ms;
	result.min = ms;
	result.max = ms;
	result.mean = ms;
	result.variance = 0.0;
	result.count = 1;
	return result;
}

double ScopedPhase::mean_seconds() const
{
	return recorded_ ? seconds_ : 0.0;
}

std::string ScopedPhase::format_section_json(std::string_view type, const TimeSection &section)
{
	return fmt::format(R"({{"type":"{}","count":{},"mean":{},"min":{},"max":{},"variance":{}}})", escape_json(type),
					   section.count, section.mean, section.min, section.max, section.variance);
}

std::string ScopedPhase::as_json() const
{
	return format_section_json(type_name(), stats());
}

TimeSection OpenMPScopedPhase::stats() const
{
	constexpr double seconds_to_ms = 1000.0;
	TimeSection result;
	result.min = boost::accumulators::min(sink_) * seconds_to_ms;
	result.max = boost::accumulators::max(sink_) * seconds_to_ms;
	result.mean = boost::accumulators::mean(sink_) * seconds_to_ms;
	result.variance = boost::accumulators::variance(sink_) * seconds_to_ms * seconds_to_ms;
	result.count = static_cast<std::size_t>(boost::accumulators::count(sink_));
	return result;
}

double OpenMPScopedPhase::mean_seconds() const
{
	return boost::accumulators::mean(sink_);
}

std::string OpenMPScopedPhase::as_json() const
{
	return format_section_json("OpenMPScopedPhase", stats());
}

PhaseTimes &PhaseTimes::instance()
{
	static PhaseTimes reg;
	return reg;
}

std::string PhaseTimes::as_json() const
{
	std::lock_guard lock(mutex_);
	std::string result = "{";
	bool first = true;
	for (const auto &name : order_)
	{
		const auto it = phases_.find(name);
		if (it == phases_.end())
			continue;
		if (!first)
			result += ", ";
		first = false;
		result += fmt::format("\"{}\": {}", escape_json(name), it->second->as_json());
	}
	result += "}";
	return result;
}

TimeSection PhaseTimes::get_section(std::string_view name) const
{
	std::lock_guard lock(mutex_);
	const auto it = phases_.find(name);
	if (it == phases_.end())
		return TimeSection{};
	return it->second->stats();
}

std::unordered_map<std::string, TimeSection> PhaseTimes::get_all_sections() const
{
	std::lock_guard lock(mutex_);
	std::unordered_map<std::string, TimeSection> result;
	result.reserve(phases_.size());
	for (const auto &[name, phase] : phases_)
		result.emplace(name, phase->stats());
	return result;
}

std::vector<std::pair<std::string, double>> PhaseTimes::get() const
{
	std::lock_guard lock(mutex_);
	std::vector<std::pair<std::string, double>> result;
	result.reserve(order_.size());
	for (const auto &name : order_)
	{
		const auto it = phases_.find(name);
		if (it != phases_.end())
			result.emplace_back(name, it->second->mean_seconds());
	}
	return result;
}

void PhaseTimes::clear()
{
	std::lock_guard lock(mutex_);
	phases_.clear();
	order_.clear();
}
