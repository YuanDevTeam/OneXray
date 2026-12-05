from app.builder import Builder


class LinuxBuilder(Builder):
    def build_app(self):
        self.fastforge_build(("zip", "deb", "rpm", "pacman"))
