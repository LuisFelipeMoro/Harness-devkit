# report.py
import numpy as np


def total(values: list[float]) -> float:
    return sum(values)


def median(values: list[float]) -> float:
    return float(np.median(values))
