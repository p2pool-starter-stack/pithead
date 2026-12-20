import pytest

import mining_dashboard.collector.containers as containers


@pytest.fixture(autouse=True)
def _clear_health_cache():
    containers.reset_container_health_cache()
    yield
    containers.reset_container_health_cache()
