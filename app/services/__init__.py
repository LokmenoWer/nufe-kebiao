"""课表业务模块。

service 负责用户锁、事务和多步骤流程。timetable_store 管理课表和变动记录，
calendar 生成日历视图，refresh_queue 计算排队顺序，mobile_sync 与 widget_tasks
分别负责设备数据的规范化和代抓任务的生命周期。
"""
