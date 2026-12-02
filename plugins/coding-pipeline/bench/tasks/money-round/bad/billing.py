# billing.py
from decimal import ROUND_HALF_EVEN, Decimal

CENT = Decimal("0.01")


def total_with_tax(price, qty, rate):
    total = Decimal(price) * qty * (Decimal(1) + Decimal(rate))
    return str(total.quantize(CENT, rounding=ROUND_HALF_EVEN))
