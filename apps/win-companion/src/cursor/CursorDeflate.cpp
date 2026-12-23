#include "cursor/CursorDeflate.hpp"

#include <boost/beast/zlib/inflate_stream.hpp>

namespace sundeck::cursor {

std::optional<std::vector<std::uint8_t>> InflateRawDeflate(
    const std::vector<std::uint8_t>& compressed,
    std::size_t expectedBytes,
    std::size_t maxOutputBytes) {
    if (compressed.empty() || expectedBytes == 0 || expectedBytes > maxOutputBytes) {
        return std::nullopt;
    }

    // Allocate one extra byte so Boost.Beast can consume the DEFLATE end-of-block symbol
    // on exact-size streams (instead of returning need_buffers) and still detect 1-byte bombs.
    std::vector<std::uint8_t> output(expectedBytes + 1);
    boost::beast::zlib::inflate_stream inflate;
    boost::beast::zlib::z_params zs{};
    zs.next_in = compressed.data();
    zs.avail_in = compressed.size();
    zs.next_out = output.data();
    zs.avail_out = output.size();

    boost::beast::error_code ec;
    inflate.write(zs, boost::beast::zlib::Flush::finish, ec);
    // Boost.Beast inflate_stream::LEN calls bi_.fill(lenbits_) even when the final
    // EOB symbol (e.g. 7-bit fixed-Huffman code 256) is already completely buffered
    // in the last byte (< lenbits_ bits remaining). Supplying one 0xFF pad byte lets
    // Boost.Beast finish peeking the real buffered EOB bits without fabricating zero EOB bits.
    if (ec == boost::beast::zlib::error::need_buffers &&
        zs.avail_in == 0 &&
        zs.total_out == expectedBytes &&
        (zs.data_type & 64) != 0) {
        const std::uint8_t pad = 0xFF;
        zs.next_in = &pad;
        zs.avail_in = 1;
        ec = {};
        inflate.write(zs, boost::beast::zlib::Flush::finish, ec);
    }
    if (ec != boost::beast::zlib::error::end_of_stream) {
        return std::nullopt;
    }
    if (zs.total_out != expectedBytes) {
        return std::nullopt;
    }
    output.resize(expectedBytes);
    return output;
}

}  // namespace sundeck::cursor
