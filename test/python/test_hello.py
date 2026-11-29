import sys
from pathlib import Path
import random
import argparse
BUILD_DIR = Path(__file__).parent.parent.parent / "build"
sys.path.insert(0, str(BUILD_DIR))

import libdistributed_knapsack as lib

def test_hello():
    lib.hello()
    assert True

def test_knapsackdp():
    random.seed(42)
    weights = [random.randint(1, 50) for x in range(30)]
    values = [random.randint(1, 50) for x in range(30)]
    capacity = random.randint(1, 1000)
    args = lib.KnapsackArguments(weights, values, capacity)
    result = lib.knapsackdp(args)
    print(f"Knapsack result: {result.totalValue}, Total Weight: {result.totalWeight}")
    resultdp = lib.knapsackdpmpi(args)
    if resultdp.totalValue>0:
        print(f"Knapsack DP MPI result: {resultdp.totalValue}, Total Weight: {resultdp.totalWeight}")

if __name__ == "__main__":
    test_hello()
    test_knapsackdp()
    print("Python test passed!")
