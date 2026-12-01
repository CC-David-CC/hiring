"""Reconstruct a private native Hiring project through the WebOS Files session."""


def read_native_project(db, names, item, ordinal):
    project, = db.execute('SELECT webos_hiring.open_native(%s,%s,%s)',(names,item,ordinal)).fetchone()
    return project
