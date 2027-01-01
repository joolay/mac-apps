import java.io.File;
import java.net.*;
import za.co.joolay.companion.Server;

/** Runs the companion's card server on the build machine: HostServer <folder> <token> <port>. */
public class HostServer {
    public static void main(String[] args) throws Exception {
        final String token = args[1];
        new Server(new File(args[0]), new Server.Token() { public String get() { return token; } }, new File(args[0], "crash.txt"), "test")
                .serve(new ServerSocket(Integer.parseInt(args[2]), 50, InetAddress.getByName("127.0.0.1")));
    }
}
