"""UTC-noon correction from the documented source-compatible mathematical facts."""
import json
import math
from functools import lru_cache
from importlib.resources import files

from .._errors import UnsupportedConstituentError

RAD = math.pi / 180.0


@lru_cache(maxsize=1)
def _facts():
    return json.loads(files('opentideconstants').joinpath('daily_facts.json').read_text(encoding='utf-8'))['facts']


def _coordinates(seconds):
    t = (seconds + 2209032000.0) / 3155760000.0
    p = 334 + 19/60 + 40.87/3600 + (3960 + 392515.94/3600)*t - (37.24/3600)*t*t - (0.045/3600)*t*t*t
    p1 = 281 + 13/60 + 15/3600 + (6189.03/3600)*t + (1.63/3600)*t*t + (0.012/3600)*t*t*t
    n = 259 + 10/60 + 57.12/3600 - (1800 + 482912.63/3600)*t + (7.58/3600)*t*t + (0.008/3600)*t*t*t
    w = (23 + 27/60 + 8.26/3600)*RAD
    j = (5 + 8/60 + 43.3546/3600)*RAD
    nr = n*RAD
    inc = math.acos(math.cos(w)*math.cos(j) - math.sin(w)*math.sin(j)*math.cos(nr))
    nu = math.asin(math.sin(j)*math.sin(nr)/math.sin(inc))
    xi = n - math.degrees(math.atan2(math.sin(w)*math.sin(nr)/math.sin(inc), math.cos(nr)*math.cos(nu) + math.sin(nr)*math.sin(nu)*math.cos(w)))
    prime = math.degrees(math.atan2(math.sin(2*inc)*math.sin(nu), math.sin(2*inc)*math.cos(nu) + 0.3347))
    double = math.degrees(math.atan2(math.sin(inc)**2*math.sin(2*nu), math.sin(inc)**2*math.cos(2*nu) + 0.0727))
    per = (p-xi)*RAD
    q = math.degrees(math.atan2(0.483*math.sin(per), math.cos(per)))
    r = math.degrees(math.atan2(math.sin(2*per), 1/(6*math.tan(inc/2)**2) - math.cos(2*per)))
    s, c, h = math.sin(inc), math.cos(inc/2), math.sin(inc/2)
    factors = {'73': (2/3-s*s)/0.5021, '74': s*s/0.1578, '75': s*c*c/0.38,
               '76': math.sin(2*inc)/0.7214, '77': s*h*h/0.0164, '78': c**4/0.9154,
               '79': s*s/0.1565, '144': (1-10*h*h+15*h**4)*c*c/0.5873,
               '149': c**6/0.8758}
    factors['206'] = factors['75']*math.sqrt(2.31+1.435*math.cos(2*per))
    factors['215'] = factors['78']*math.sqrt(1-12*math.tan(inc/2)**2*math.cos(2*per)+36*math.tan(inc/2)**4)
    factors['227'] = math.sqrt(0.8965*math.sin(2*inc)**2+0.6001*math.sin(2*inc)*math.cos(nu)+0.1006)
    factors['235'] = math.sqrt(19.0444*s**4+2.7702*s*s*math.cos(2*nu)+0.0981)
    angles = {'xi': xi, 'nu': math.degrees(nu), 'nu_prime': prime, 'twice_nu_double_prime': double,
              'q': q, 'r': r, 'perigee_minus_xi_minus_q': p-xi-q}
    return p, p1, n, angles, factors


def corrections(names, seconds):
    p, p1, n, angles, factors = _coordinates(seconds)
    result = []
    facts = _facts()
    for name in names:
        fact = facts.get(name)
        if fact is None:
            raise UnsupportedConstituentError(f'unsupported daily constituent {name}', constituent=name)
        satellites = fact.get('harmonic_satellites')
        if satellites is not None:
            real, imag = 1.0, 0.0
            for row in satellites:
                theta = (row['phase_degrees'] + row['perigee']*p + row['node']*n + row['solar_perigee']*p1)*RAD
                real += row['weight']*math.cos(theta)
                imag += row['weight']*math.sin(theta)
            result.append((math.hypot(real, imag), math.degrees(math.atan2(imag, real)), 0.0))
        else:
            weights = fact['angular_weights']
            factor = math.prod(factors[k]**v for k, v in fact['factor_powers'].items())
            result.append((factor, sum(angles[k]*v for k, v in weights.items()), weights.get('q', 0.0)))
    return p, result
