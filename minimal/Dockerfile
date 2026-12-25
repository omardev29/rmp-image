FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

ENV HOME=/home/dev \
    CC=clang \
    CXX=clang++ \
    EDITOR=nvim

COPY packages.sh /opt/rmp/
RUN /opt/rmp/packages.sh

COPY nvim /home/dev/.config/nvim
COPY lazyvim.sh /opt/rmp/
RUN /opt/rmp/lazyvim.sh

WORKDIR /work
CMD ["bash"]
