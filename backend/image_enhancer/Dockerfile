FROM public.ecr.aws/lambda/python:3.12

# Set writable cache directories inside Lambda /tmp (or bake U2-Net model at build time)
ENV U2NET_HOME=/var/task/.u2net
ENV NUMBA_CACHE_DIR=/tmp/numba_cache
ENV MPLCONFIGDIR=/tmp/mpl_config

RUN dnf install -y mesa-libGL glib2 && dnf clean all

COPY requirements-rembg.txt ${LAMBDA_TASK_ROOT}/requirements.txt
RUN pip install --no-cache-dir -r ${LAMBDA_TASK_ROOT}/requirements.txt

# Pre-download u2netp (lightweight ~4.7MB) or u2net model during image build for fast cold starts
RUN mkdir -p /var/task/.u2net && \
    python -c "from rembg import new_session; new_session('u2netp')" || true

COPY handler.py ${LAMBDA_TASK_ROOT}/

CMD ["handler.lambda_handler"]
