#include <QGuiApplication>

extern "C" int music_player_run();

int main(int argc, char *argv[])
{
    Q_UNUSED(argc);
    Q_UNUSED(argv);
    return music_player_run();
}
