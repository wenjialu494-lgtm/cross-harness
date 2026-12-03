class ExpenseError(Exception):
    """报销预算域基础异常。"""


class ValidationError(ExpenseError):
    """输入校验失败（如金额非法）。"""


class PermissionDeniedError(ExpenseError):
    """鉴权失败、越权或跨租户访问。"""


class InsufficientBudgetError(ExpenseError):
    """部门可用预算不足。"""


class InvalidStateError(ExpenseError):
    """非法的单据状态流转。"""


class NotFoundError(ExpenseError):
    """单据或部门不存在。"""
