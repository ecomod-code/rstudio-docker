# Pinned deliberately: the floating :4.6 tag moves R and the whole system
# library set underneath you. Revert to :4.6 if you want automatic patch bumps.
FROM rocker/geospatial:4.6.2

# ----- system deps -----
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      software-properties-common \
      jags \
      gsl-bin libgsl-dev \
      libglpk40 \
      cmake \
      htop \
      gnupg2 \
      libzmq3-dev \
      libgmp-dev \
      libssh-dev \
      openjdk-21-jre \
      openssh-client \
      python3-dev \
      python3-pip \
      libmagick++-dev libmagickwand-dev libmagickcore-dev \
      curl git ca-certificates && \
    rm -rf /var/lib/apt/lists/*

# ----- R packages -----
RUN install2.r --error \
     bench \
     betapart \
     clustermq \
     devtools \
     furrr \
     future \
     future.apply \
     future.batchtools \
     igraph \
     landscapemetrics \
     magick \
     microbenchmark \
     nlrx \
     plotrix \
     rasterVis \
     rcdd \
     Rcpp \
     remotes \
     RInside \
     rslurm \
     skimr \
     ssh \
     targets \
     tidyverse \
     usethis \
     vegan \
     withr

# rjags 5.x needs JAGS 5; Ubuntu ships JAGS 4.3.2. 4-18 is the last
# release for JAGS 4 - bump together with JAGS.
RUN Rscript -e 'remotes::install_version("rjags", version = "4-18", upgrade = "never"); \
                stopifnot(packageVersion("rjags") == "4.18")'

# ----- GitHub installs -----
RUN Rscript -e 'remotes::install_github("EFForTS-B10/Refforts@dev2.0", upgrade = "never")' && \
    Rscript -e 'remotes::install_github("ropensci/NLMR", upgrade = "never")' && \
    Rscript -e 'remotes::install_github("ropensci/landscapetools", upgrade = "never")'

# ----- Persist JAVA_HOME and add to PATH -----
ENV JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
ENV PATH="${JAVA_HOME}/bin:${PATH}"

# ---------- InVEST 3.11.0 via micromamba (Python 3.9) ----------
# 3.11.0 is pinned on purpose for NetVest compatibility. Current upstream is
# 3.20.x - do not bump without checking NetVest first.
ARG MAMBA_ROOT=/opt/conda
ENV MAMBA_ROOT_PREFIX=${MAMBA_ROOT}
# Appended, not prepended: putting the conda env first shadows the system
# python3 for every process in the image, which igraph's own troubleshooting
# docs explicitly warn against.
ENV PATH=$PATH:${MAMBA_ROOT}/envs/invest/bin

# 1) micromamba (static binary from GitHub releases; pinned so a rebuild
#    doesn't silently pick up a new major, and -f/--retry so a flaky
#    download fails loudly instead of feeding an error page to the next step)
ARG MICROMAMBA_VERSION=2.10.0-0
RUN curl -fsSL --retry 5 --retry-delay 5 \
      "https://github.com/mamba-org/micromamba-releases/releases/download/${MICROMAMBA_VERSION}/micromamba-linux-64" \
      -o /usr/local/bin/micromamba && \
    chmod +x /usr/local/bin/micromamba && \
    micromamba --version

# 2) env with compatible pins. setuptools<81 keeps pkg_resources, which
#    InVEST 3.11 imports at startup; setuptools 81 removed it.
RUN micromamba create -y \
      -r ${MAMBA_ROOT} \
      -n invest \
      -c conda-forge \
      python=3.9 \
      natcap.invest==3.11.0 \
      "numpy>=1.20,<1.24" \
      "gdal>=3.2,<3.6" \
      "setuptools<81" \
      pip && \
    micromamba clean -a -y

# 3) headless proof
RUN ${MAMBA_ROOT}/envs/invest/bin/python -c "import natcap.invest as i; print(i.__version__)" && \
    ${MAMBA_ROOT}/envs/invest/bin/python -V && \
    gdalinfo --version
# ---------- end InVEST ----------

# ---------- NetLogo multi-version (6.2.1, 6.4.0, 7.0.4) + NetVest ----------
ARG NETLOGO_ROOT=/opt/netlogo
ARG NETLOGO_NetVEST=6.2.1
ARG NETLOGO_6=6.4.0
ARG NETLOGO_7=7.0.4

# Choose 6.2.1 as the default for NetVEST.
# JAVA_TOOL_OPTIONS reaches the NetLogo JVMs that nlrx starts (rocker copies
# ENV into Renviron.site):
# - --add-opens: the nw extension's Gephi/NetBeans code reflects into
#   java.lang.ref on unload; Java 17+ blocks that, and nlrx then reports
#   "Output file is empty".
# - disableMediaLib: silences a harmless JAI stack trace from the gis
#   extension ("Could not find mediaLib accelerator wrapper classes").
ENV NETLOGO_ROOT=${NETLOGO_ROOT} \
    NETLOGO_DEFAULT=${NETLOGO_NetVEST} \
    NETVEST_HOME=/opt/NetVest \
    JAVA_TOOL_OPTIONS="-Djava.awt.headless=true --add-opens=java.base/java.lang.ref=ALL-UNNAMED -Dcom.sun.media.jai.disableMediaLib=true"

# Fetch & install the three NetLogo versions
RUN set -eux; \
    mkdir -p "${NETLOGO_ROOT}"; \
    for v in ${NETLOGO_NetVEST} ${NETLOGO_6} ${NETLOGO_7}; do \
      url="https://downloads.netlogo.org/${v}/NetLogo-${v}-64.tgz"; \
      tmp="/tmp/netlogo-${v}.tgz"; \
      dest="${NETLOGO_ROOT}/${v}"; \
      echo "Downloading $url"; \
      curl -L "$url" -o "$tmp"; \
      mkdir -p "$dest"; \
      tar -xzf "$tmp" -C "$dest" --strip-components=1; \
      rm -f "$tmp"; \
    done

# Point the py extension at the InVEST env instead of PATH (which finds the
# system python3, see the PATH note above). The py extension bundled with
# 6.2.1 (0.4.x) reads python.properties; the LanguageLibrary-based one in
# 6.4/7 reads py.properties. Each ignores the other file. 6.2.1 keeps
# extensions under app/, 6.4/7 do not.
RUN set -eux; \
    for v in ${NETLOGO_NetVEST} ${NETLOGO_6} ${NETLOGO_7}; do \
      d="${NETLOGO_ROOT}/${v}/app/extensions/.bundled/py"; \
      [ -d "$d" ] || d="${NETLOGO_ROOT}/${v}/extensions/.bundled/py"; \
      test -d "$d"; \
      echo "python3=${MAMBA_ROOT}/envs/invest/bin/python3" > "$d/python.properties"; \
      echo "runtimePath=${MAMBA_ROOT}/envs/invest/bin" > "$d/py.properties"; \
    done

# Canonical, read-only NetVest (works for Docker & Apptainer)
RUN git clone --depth 1 https://github.com/EFForTS-B10/NetVest.git "${NETVEST_HOME}" \
 && find "${NETVEST_HOME}" -type d -exec chmod a+rx {} \; \
 && find "${NETVEST_HOME}" -type f -exec chmod a+r {} \;

# To make a writable copy of NetVest, e.g. for development:    
## mkdir -p "$HOME/NetVest"
## cp -rL /opt/NetVest/. "$HOME/NetVest/"
## or: git clone https://github.com/EFForTS-B10/NetVest.git "$HOME/NetVest"

# ---------- end NetLogo + NetVest ----------

# RStudio server tweak
RUN echo "session-timeout-minutes=0" >> /etc/rstudio/rsession.conf

# ---------- smoke test ----------
# Fails the build rather than shipping an image that breaks at runtime.
# igraph is the canary: it has one of the largest .rdb files on CRAN, and R
# 4.5.x built against libdeflate could not decompress it ("internal error 1 in
# R_decompress1 with libdeflate" - 1782 of 1785 objects failed, for binary and
# source installs alike). R 4.6.1 fixes this; verified 1785/1785 on stock
# libdeflate 1.19. The ldd line records which libdeflate is in play, so a
# regression is visible in the build log.
RUN set -eux; \
    ldd /usr/local/lib/R/lib/libR.so | grep -i deflate; \
    Rscript -e 'pkgs <- c("tidyverse", "igraph", "terra", "sf", "vegan", \
                          "nlrx", "targets", "landscapemetrics", "rjags"); \
                for (p in pkgs) library(p, character.only = TRUE); \
                stopifnot(igraph::gsize(igraph::make_ring(10)) == 10); \
                cat("smoke test OK\n")'; \
    py="$(sed -n 's/^python3=//p' "${NETLOGO_ROOT}/${NETLOGO_NetVEST}/app/extensions/.bundled/py/python.properties")"; \
    "$py" -c "import natcap.invest, pkg_resources; from osgeo import gdal; print('NetLogo py OK')"
# ---------- end smoke test ----------
