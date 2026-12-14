// qmlprobe: run a non-visual QML file (QtQml/QtSensors objects) for N seconds and print its console output.
// Usage: qmlprobe <file.qml> [seconds=15]
#include <QCoreApplication>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QTimer>
#include <cstdio>
#include <cstdlib>

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    if (argc < 2) { std::fprintf(stderr, "usage: qmlprobe <file.qml> [seconds]\n"); return 2; }
    QQmlEngine engine;
    QQmlComponent component(&engine, QUrl::fromLocalFile(QString::fromLocal8Bit(argv[1])));
    QObject *root = component.create();
    if (!root) { std::fprintf(stderr, "%s\n", qPrintable(component.errorString())); return 1; }
    QTimer::singleShot((argc > 2 ? std::atoi(argv[2]) : 15) * 1000, &app, &QCoreApplication::quit);
    const int rc = app.exec();
    delete root;
    return rc;
}
