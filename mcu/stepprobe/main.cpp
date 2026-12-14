// stepprobe: print the step counter's readings for N seconds (read-only; it turns the sensor on like a
// watch face does). Usage: stepprobe [seconds=20] [alwayson|restart]
#include <QCoreApplication>
#include <QDateTime>
#include <QStepCounterSensor>
#include <QTimer>
#include <cstdio>
#include <cstdlib>

static QString now() { return QDateTime::currentDateTime().toString("HH:mm:ss.zzz"); }

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    const int secs = argc > 1 ? std::atoi(argv[1]) : 20;
    QStepCounterSensor sensor;
    if (argc > 2 && QByteArray(argv[2]) == "alwayson") sensor.setAlwaysOn(true);   // keep running with the screen off
    int events = 0;
    QObject::connect(&sensor, &QSensor::readingChanged, [&] {
        ++events;
        std::printf("%s reading steps=%d (ts %llu)\n", qPrintable(now()), sensor.reading()->steps(),
                    (unsigned long long)sensor.reading()->timestamp());
        std::fflush(stdout);
    });
    if (!sensor.start()) {
        std::fprintf(stderr, "%s cannot start the step counter (backend '%s')\n", qPrintable(now()),
                     sensor.identifier().constData());
        return 1;
    }
    std::printf("%s started (backend '%s', alwaysOn %d), initial %s\n", qPrintable(now()), sensor.identifier().constData(), sensor.isAlwaysOn(),
                sensor.reading() ? qPrintable(QString("steps=%1").arg(sensor.reading()->steps())) : "none");
    std::fflush(stdout);
    if (argc > 2 && QByteArray(argv[2]) == "restart") {   // stop, then start again on the same session
        QTimer::singleShot(1500, &app, [&] { std::printf("%s stop\n", qPrintable(now())); sensor.stop(); });
        QTimer::singleShot(1800, &app, [&] { std::printf("%s start again: %d\n", qPrintable(now()), sensor.start()); std::fflush(stdout); });
    }
    QTimer::singleShot(secs * 1000, &app, [&] {
        std::printf("%s done: %d readings in %d s\n", qPrintable(now()), events, secs);
        app.quit();
    });
    return app.exec();
}
