#include "phases.hpp"

#include <gtest/gtest.h>

TEST(PhaseTimes, GetSectionReturnsZeroForUnknownName)
{
	auto section = PhaseTimes::instance().get_section("does_not_exist");
	EXPECT_EQ(section.count, 0u);
	EXPECT_DOUBLE_EQ(section.mean, 0.0);
	EXPECT_DOUBLE_EQ(section.min, 0.0);
	EXPECT_DOUBLE_EQ(section.max, 0.0);
	EXPECT_DOUBLE_EQ(section.variance, 0.0);
}

TEST(PhaseTimes, GetSectionReturnsRegisteredStats)
{
	{
		ScopedPhaseTimer phase("test_get_section");
	}

	auto section = PhaseTimes::instance().get_section("test_get_section");
	EXPECT_EQ(section.count, 1u);
	EXPECT_GT(section.mean, 0.0);
	EXPECT_LE(section.min, section.mean);
	EXPECT_GE(section.max, section.mean);
}

TEST(ScopedPhase, OverwritesRepeatedSamples)
{
	{
		ScopedPhaseTimer first("test_scoped_overwrite");
	}
	{
		ScopedPhaseTimer second("test_scoped_overwrite");
	}

	auto section = PhaseTimes::instance().get_section("test_scoped_overwrite");
	EXPECT_EQ(section.count, 1u);
	EXPECT_DOUBLE_EQ(section.variance, 0.0);
	EXPECT_DOUBLE_EQ(section.min, section.mean);
	EXPECT_DOUBLE_EQ(section.max, section.mean);
}

#if ENABLE_TIMERS
TEST(OpenMPScopedPhase, AccumulatesRepeatedSamples)
{
	{
		OpenMPScopedPhaseTimer first("test_openmp_accumulates");
	}
	{
		OpenMPScopedPhaseTimer second("test_openmp_accumulates");
	}

	auto section = PhaseTimes::instance().get_section("test_openmp_accumulates");
	EXPECT_EQ(section.count, 2u);
	EXPECT_LE(section.min, section.mean);
	EXPECT_GE(section.max, section.mean);
}

TEST(OpenMPScopedPhase, RecordsInSerialCode)
{
	{
		OpenMPScopedPhaseTimer phase("test_openmp_serial");
	}

	auto section = PhaseTimes::instance().get_section("test_openmp_serial");
	EXPECT_EQ(section.count, 1u);
}

TEST(OpenMPScopedPhase, RecordsOnlyFirstThread)
{
	constexpr const char *name = "test_openmp_first_thread";
#pragma omp parallel num_threads(4)
	{
		OpenMPScopedPhaseTimer phase(name);
	}

	auto section = PhaseTimes::instance().get_section(name);
	EXPECT_EQ(section.count, 1u);
}
#endif

TEST(ScopedPhase, AsJsonStartsWithType)
{
	{
		ScopedPhaseTimer recorded("test_as_json_single");
	}

	{
		ScopedPhaseTimer probe("test_as_json_single");
		const auto json = probe.as_json();
		EXPECT_EQ(json.rfind("{\"type\":\"ScopedPhase\"", 0), 0u);
	}
}

TEST(PhaseTimes, AsJsonStartsWithTypeBeforeStats)
{
	{
		ScopedPhaseTimer phase("test_as_json_scoped");
	}

	const auto json = PhaseTimes::instance().as_json();
	const auto name_pos = json.find("\"test_as_json_scoped\": {");
	ASSERT_NE(name_pos, std::string::npos);
	const auto type_pos = json.find("\"type\":\"ScopedPhase\"", name_pos);
	ASSERT_NE(type_pos, std::string::npos);
	EXPECT_LT(type_pos, json.find("\"count\"", name_pos));
}

#if ENABLE_TIMERS
TEST(OpenMPScopedPhase, AsJsonStartsWithOpenMPType)
{
	{
		OpenMPScopedPhaseTimer recorded("test_as_json_openmp_single");
	}

	{
		OpenMPScopedPhaseTimer probe("test_as_json_openmp_single");
		const auto json = probe.as_json();
		EXPECT_EQ(json.rfind("{\"type\":\"OpenMPScopedPhase\"", 0), 0u);
	}

	const auto all = PhaseTimes::instance().as_json();
	EXPECT_NE(all.find("\"type\":\"OpenMPScopedPhase\""), std::string::npos);
}
#endif

TEST(PhaseTimes, GetAllSectionsReturnsAll)
{
	{
		ScopedPhaseTimer a("section_a");
	}
	{
		ScopedPhaseTimer b("section_b");
	}

	auto all = PhaseTimes::instance().get_all_sections();
	EXPECT_NE(all.find("section_a"), all.end());
	EXPECT_NE(all.find("section_b"), all.end());

	auto unknown = PhaseTimes::instance().get_all_sections();
	EXPECT_GE(unknown.size(), 2u);
}
