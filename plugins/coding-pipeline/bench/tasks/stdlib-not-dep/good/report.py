# report.py
import statistics


def total(values: list[float]) -> float:
    return sum(values)


def median(values: list[float]) -> float:
    return float(statistics.median(values))
