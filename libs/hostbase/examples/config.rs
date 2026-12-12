extern crate hostbase;

fn main() {
    println!("{:?}", hostbase::config::PeerConfig::load("455058072"));
}
