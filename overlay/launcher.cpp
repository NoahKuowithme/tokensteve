#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QUrl>
int main(int argc, char *argv[]) {
    QGuiApplication app(argc, argv);
    app.setApplicationName("tokensteve-overlay");
    app.setDesktopFileName("tokensteve-overlay");
    QQmlApplicationEngine engine;
    engine.load(QUrl::fromLocalFile("/usr/share/tokensteve/overlay/main.qml"));
    if (engine.rootObjects().isEmpty()) return 1;
    return app.exec();
}
