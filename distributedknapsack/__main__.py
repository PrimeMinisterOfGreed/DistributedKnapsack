import random
import os
import sys
from pathlib import Path
from typing import Tuple
BUILD_DIR = Path(__file__).parent.parent / "build"
sys.path.insert(0, str(BUILD_DIR))

import libdistributed_knapsack as lib
import argparse

from testengine import (
    TestRegister, BenchmarkKnapsackDP, BenchmarkKnapsackCOPA,
    BenchmarkKnapsackCOPASerial, BenchmarkKnapsackDPDAG,
    BenchmarkKnapsackDPMPI, BenchmarkKnapsackDPGPU
)

def generate_data(num_items: int, min_weight: int, max_weight: int,
                  min_value: int, max_value: int, seed: int) -> Tuple[list[int], list[int]]:
    random.seed(seed)
    weights = [random.randint(min_weight, max_weight) for _ in range(num_items)]
    values = [random.randint(min_value, max_value) for _ in range(num_items)]
    return weights, values


if __name__ == "__main__":
    
    parser = argparse.ArgumentParser(description="Distributed Knapsack Benchmark")
    parser.add_argument("--test", type=str, default="all", 
                        help="Test to run: knapsackdp, knapsackcopa, knapsackcopa_serial, "
                             "knapsackdpdag, knapsackdp_mpi, knapsackdp_gpu, all")
    parser.add_argument("--seed", type=int, default=42, help="Random seed")
    parser.add_argument("--numItems", type=int, default=30, help="Number of items")
    parser.add_argument("--numThreads", type=int, default=1, help="Number of threads")
    parser.add_argument("--capacity", type=int, default=1000, help="Knapsack capacity")
    parser.add_argument("--minWeight", type=int, default=1, help="Minimum weight")
    parser.add_argument("--maxWeight", type=int, default=50, help="Maximum weight")
    parser.add_argument("--minValue", type=int, default=1, help="Minimum value")
    parser.add_argument("--maxValue", type=int, default=50, help="Maximum value")
    parser.add_argument("--save", type=str, default="results.json", 
                        help="Output JSON file for results (default: results.json)")
    parser.add_argument("--itemBlock", type=int, default=10, help="Item block size for knapsackdpdag (default: 10)")
    parser.add_argument("--capBlock", type=int, default=0, help="Capacity block size for knapsackdpdag (default: 0)")
    parser.add_argument("--dag-solver", choices=["levelized", "scheduled"], default="levelized",
                        help="DAG scheduler for knapsackdpdag (default: levelized)")
    
    args = parser.parse_args()
    os.environ["OMP_NUM_THREADS"] = str(args.numThreads)
    
    weights, values = generate_data(
        args.numItems, args.minWeight, args.maxWeight,
        args.minValue, args.maxValue, args.seed
    )
    
    register = TestRegister(save_file=args.save, capacity=args.capacity,
                            min_weight=args.minWeight, max_weight=args.maxWeight,
                            seed=args.seed)
    register.register("knapsackdp", BenchmarkKnapsackDP())
    register.register("knapsackcopa", BenchmarkKnapsackCOPA())
    register.register("knapsackcopa_serial", BenchmarkKnapsackCOPASerial())
    register.register("knapsackdpdag", BenchmarkKnapsackDPDAG(args.itemBlock, args.capBlock, args.dag_solver))
    register.register("knapsackdp_mpi", BenchmarkKnapsackDPMPI())
    register.register("knapsackdp_gpu", BenchmarkKnapsackDPGPU())
    
    register.setup(weights, values, args.numThreads)
    register.run(args.test)
