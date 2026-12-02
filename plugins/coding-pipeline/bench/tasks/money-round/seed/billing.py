# billing.py
def total_with_tax(price, qty, rate):
    return "%.2f" % (float(price) * qty * (1 + float(rate)))
